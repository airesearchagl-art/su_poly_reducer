require 'sketchup.rb'
require 'tmpdir'

module SuPolyReducer
  PLUGIN_DIR = File.dirname(File.expand_path(__FILE__))

  # ---------------------------------------------------------------------------
  # HtmlDialog
  # ---------------------------------------------------------------------------
  def self.show_dialog
    dlg = UI::HtmlDialog.new(
      dialog_title:    'SU Poly Reducer',
      preferences_key: 'su_poly_reducer',
      width:  320,
      height: 250
    )
    dlg.set_html(<<~HTML)
      <!DOCTYPE html>
      <html>
      <head>
        <meta charset="utf-8">
        <style>
          body  { font-family: sans-serif; padding: 16px; margin: 0; }
          h3    { margin-top: 0; }
          .row  { display: flex; align-items: center; gap: 8px; margin-bottom: 8px; }
          label { width: 56px; font-size: 13px; }
          input[type=range] { flex: 1; }
          #ratio-label { width: 40px; text-align: right; font-size: 13px; }
          .note { font-size: 11px; color: #888; margin: 0 0 14px; }
          button { padding: 8px 24px; font-size: 14px; cursor: pointer; }
          button:disabled { opacity: 0.5; cursor: not-allowed; }
          #status {
            display: none;
            align-items: center;
            gap: 10px;
            margin-top: 12px;
            font-size: 13px;
            color: #555;
          }
          .spinner {
            width: 18px; height: 18px;
            border: 3px solid #ddd;
            border-top-color: #555;
            border-radius: 50%;
            animation: spin 0.8s linear infinite;
            flex-shrink: 0;
          }
          @keyframes spin { to { transform: rotate(360deg); } }
        </style>
      </head>
      <body>
        <h3>SU Poly Reducer</h3>
        <div class="row">
          <label>残す割合</label>
          <input type="range" id="ratio" min="1" max="99" value="50"
                 oninput="document.getElementById('ratio-label').textContent = this.value + '%'">
          <span id="ratio-label">50%</span>
        </div>
        <p class="note">値が小さいほどポリゴンを大きく削減します</p>
        <button id="btn" onclick="startProcess()">実行</button>
        <div id="status">
          <div class="spinner"></div>
          <span>軽量化処理中...（数秒フリーズします）</span>
        </div>
        <script>
          function startProcess() {
            document.getElementById('btn').disabled = true;
            document.getElementById('status').style.display = 'flex';
            var ratio = parseInt(document.getElementById('ratio').value) / 100;
            sketchup.run(ratio);
          }
          function resetUI() {
            document.getElementById('btn').disabled = false;
            document.getElementById('status').style.display = 'none';
          }
        </script>
      </body>
      </html>
    HTML
    # ratio は 0.01〜0.99 の Float として Ruby 側へ渡される。dlg をクロージャで捕捉する。
    dlg.add_action_callback('run') { |_ctx, ratio| run(ratio.to_f, dlg) }
    dlg.show
  end

  # ---------------------------------------------------------------------------
  # Pipeline: export (local-space OBJ) → Python QEM → import → reposition
  # ---------------------------------------------------------------------------
  # dlg は show_dialog が生成した HtmlDialog をクロージャ経由で受け取る。
  # 成功時は dlg.close、失敗時は dlg.execute_script('resetUI()') でボタンを復活させる。
  def self.run(ratio = 0.5, dlg = nil)
    model   = Sketchup.active_model
    targets = model.selection.select { |e|
      e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
    }

    if targets.empty?
      dlg.execute_script('resetUI()') if dlg
      UI.messagebox('グループまたはコンポーネントを選択してください。')
      return
    end

    entity             = targets.first
    original_transform  = entity.transformation
    saved_material      = entity.material       # erase 後にオブジェクトが無効になる前に退避する
    saved_back_material = entity.back_material

    tmp_dir    = Dir.tmpdir
    input_obj  = File.join(tmp_dir, 'su_poly_input.obj')
    output_obj = File.join(tmp_dir, 'su_poly_output.obj')

    write_obj_local(entity, input_obj)

    py_script = File.join(PLUGIN_DIR, 'backend', 'reducer.py')
    unless system('python', py_script, input_obj, output_obj, ratio.to_s)
      dlg.execute_script('resetUI()') if dlg
      UI.messagebox("Python バックエンドの実行に失敗しました。\n" \
                    "python コマンドが PATH に通っているか確認してください。")
      return
    end
    unless File.exist?(output_obj)
      dlg.execute_script('resetUI()') if dlg
      UI.messagebox('出力 OBJ が生成されませんでした。reducer.py のログを確認してください。')
      return
    end

    # 削除 → definitions.load → add_instance を 1 Undo にまとめる
    model.start_operation('Poly Reduce', true)
    begin
      model.entities.erase_entities([entity])

      # definitions.load はダイアログを一切出さずに OBJ を ComponentDefinition として取り込む。
      # add_instance で original_transform を直接渡すため、
      # 選択状態への依存なく位置・回転・スケールを確実に復元できる。
      defn = model.definitions.load(output_obj)
      inst = model.entities.add_instance(defn, original_transform)

      # 元エンティティのマテリアルを軽量化後のインスタンスに引き継ぐ
      inst.material      = saved_material      if saved_material
      inst.back_material = saved_back_material if saved_back_material

      # definitions.load が積み上げた未使用のコンポーネント定義を除去する
      model.definitions.purge_unused

      model.commit_operation
      dlg.close if dlg  # 正常完了 → ダイアログを自動で閉じる
    rescue => e
      model.abort_operation
      dlg.execute_script('resetUI()') if dlg
      UI.messagebox("エラー: #{e.message}")
    end
  end

  # ---------------------------------------------------------------------------
  # OBJ export helpers
  # ---------------------------------------------------------------------------

  # エンティティのローカル座標系で OBJ を書き出す。UV 座標も vt 行として出力する。
  # ネストした Group/ComponentInstance はサブ変換を蓄積しながら再帰的にフラット化する。
  def self.write_obj_local(entity, path)
    verts = []
    uvs   = []
    tris  = []
    collect_faces(entity, Geom::Transformation.new, verts, uvs, tris)
    File.open(path, 'w') do |f|
      f.puts '# SuPolyReducer export'
      verts.each { |v| f.printf("v %.6f %.6f %.6f\n", v.x.to_f, v.y.to_f, v.z.to_f) }
      uvs.each do |uvq|
        # uvq は SketchUp の UVQ 同次座標（x=u*q, y=v*q, z=q）。z で割って正規化する。
        if uvq && uvq.z.abs > 1e-10
          f.printf("vt %.6f %.6f\n", uvq.x / uvq.z, uvq.y / uvq.z)
        else
          f.puts "vt 0.000000 0.000000"
        end
      end
      # v と vt は収集時に 1:1 で対応しているので同一インデックスを使って v_idx/vt_idx 形式で書く
      tris.each { |t| f.puts "f #{t.map { |i| "#{i}/#{i}" }.join(' ')}" }
    end
  end

  # container 内の全面を三角形に分解して頂点・UV・面インデックスを収集する。
  # xform はコンテナのローカル空間からトップレベルエンティティのローカル空間への累積変換。
  def self.collect_faces(container, xform, verts, uvs, tris)
    inner = container.is_a?(Sketchup::ComponentInstance) ?
      container.definition.entities : container.entities

    inner.each do |ent|
      case ent
      when Sketchup::Face
        # MESH_UVQ_FRONT(1) フラグでフロント面の UVQ 座標込みのメッシュを生成する
        mesh = ent.mesh(1)
        mesh.polygons.each do |poly|
          # poly は符号付き 1-based 頂点インデックスの配列
          indices = poly.map { |vi|
            pt  = xform * mesh.point_at(vi.abs)
            uvq = mesh.uv_at(vi.abs)  # UVQ 同次座標 Point3d。テクスチャなし面では nil。
            verts << pt
            uvs   << uvq
            verts.length  # OBJ は 1-based インデックス
          }
          tris << indices
        end
      when Sketchup::Group, Sketchup::ComponentInstance
        sub_xform = xform * ent.transformation
        collect_faces(ent, sub_xform, verts, uvs, tris)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Registration
  # ---------------------------------------------------------------------------
  unless file_loaded?(__FILE__)
    UI.menu('Plugins').add_item('SU Poly Reducer') { SuPolyReducer.show_dialog }
    file_loaded(__FILE__)
  end
end
