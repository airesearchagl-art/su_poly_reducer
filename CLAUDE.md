# CLAUDE.md — SU Poly Reducer コードベース仕様

このファイルは Claude Code がコードベースを理解するための仕様書です。

---

## プロジェクト概要

SketchUp 用ポリゴン削減プラグイン。Ruby（SketchUp API）と Python（trimesh / fast-simplification）を
OBJ ファイル経由でパイプライン接続し、選択オブジェクトを QEM でワンクリック軽量化する。

---

## ファイル構成と役割

```
src/
├── su_poly_reducer.rb          ← ローダー。SketchupExtension を登録するだけ。
└── su_poly_reducer/
    ├── main.rb                 ← コア。HtmlDialog・パイプライン・OBJ 書き出し全体。
    └── backend/
        ├── reducer.py          ← Python バックエンド。QEM・UV 転写・MTL 出力。
        └── requirements.txt    ← trimesh / scipy / fast-simplification
```

---

## Ruby 側（main.rb）の設計

### エントリポイント

- `SuPolyReducer.show_dialog` — Plugins メニューから呼ばれる。HtmlDialog を生成して表示。
- `SuPolyReducer.run(ratio, dlg)` — ダイアログの「実行」ボタンが `sketchup.run(ratio)` を
  呼び出したときに起動するパイプライン本体。

### パイプライン順序（run メソッド）

```
1. 選択エンティティのバリデーション（Group / ComponentInstance のみ）
2. entity.transformation を original_transform として保存
3. entity.material / entity.back_material を saved_material* として保存（erase 前に必須）
4. write_obj_local(entity, input_obj)  ← ローカル座標系 OBJ 書き出し
5. system('python', py_script, input_obj, output_obj, ratio.to_s)  ← 同期実行
6. model.start_operation('Poly Reduce', true)
7.   model.entities.erase_entities([entity])
8.   defn = model.definitions.load(output_obj)
9.   inst = model.entities.add_instance(defn, original_transform)
10.  inst.material = saved_material if saved_material
11.  inst.back_material = saved_back_material if saved_back_material
12.  model.definitions.purge_unused
13.  model.commit_operation
14.  dlg.close
```

### エラーハンドリング

早期リターン（バリデーション失敗・Python 失敗）では `dlg.execute_script('resetUI()')` で
ダイアログのボタンを再活性化する。`rescue` 内も同様。

### OBJ 書き出し（write_obj_local / collect_faces）

- `ent.mesh(1)` — MESH_UVQ_FRONT フラグで UV 込みのポリゴンメッシュを取得。
- `mesh.uv_at(vi.abs)` — UVQ 同次座標（x=u*q, y=v*q, z=q）を返す。z で割って正規化。
- テクスチャなし面では `nil` が返るので `if uvq && uvq.z.abs > 1e-10` でガード。
- `collect_faces` は `xform` を累積しながら Group / ComponentInstance を再帰走査する。
  ネストの各レベルで `sub_xform = xform * ent.transformation` を計算して渡す。
- 面インデックスは `v_idx/vt_idx` 形式（v と vt は 1:1 で同一インデックス）。

### HtmlDialog の JS ↔ Ruby 連携

| JS 側 | Ruby 側 |
|-------|---------|
| `sketchup.run(ratio)` | `add_action_callback('run') { \|_ctx, ratio\| run(ratio.to_f, dlg) }` |
| `resetUI()` 関数を定義 | `dlg.execute_script('resetUI()')` で呼び出す |
| 処理完了 | `dlg.close` |

`dlg` はクロージャでキャプチャしてコールバックに渡す。クラス変数は使わない。

---

## Python 側（reducer.py）の設計

### ロードポリシー

```python
trimesh.load(src, process=False)
# force="mesh" は使わない → マルチマテリアル OBJ が Scene として保持される
```

戻り値が `trimesh.Scene` の場合はマルチマテリアル処理、`trimesh.Trimesh` の場合は
単一メッシュ処理にディスパッチする。

### QEM（_simplify_trimesh）

```python
fast_simplification.simplify(pts, tri, target_reduction, agg=3)
# target_reduction = 1.0 - ratio  （削除率）
# agg=3: moderate。agg=0 は削減不能、agg=7（デフォルト）は形状劣化が大きい
```

`fast_simplification` v0.1.x には `point_arrays`（UV 込みコスト関数）が存在しないため、
簡略化後に cKDTree で UV を転写する。

### UV 転写（_transfer_uv）

```python
_, idx = cKDTree(orig_pts).query(out_pts)
new_uv = orig_uv[idx]
```

QEM 後の各頂点に最近傍元頂点の UV を割り当てる。完全一致ではないが、素材内の
UV シームにおける激しい引き伸ばしを防げる。

### マルチマテリアル処理（_reduce_scene）

```python
for name, mesh in scene.geometry.items():
    new_geoms[name] = _simplify_trimesh(mesh, target_reduction)
return trimesh.Scene(geometry=new_geoms)
```

マテリアルグループをまたいで頂点が結合されないため、材料境界の UV シームが完全保持される。

### エクスポート

```python
simplified.export(dst)
# trimesh が TextureVisuals を持つ Scene を export すると .mtl を自動生成する
```

---

## 既知の制限と注意点

| 項目 | 詳細 |
|------|------|
| Python PATH | SketchUp が起動したシェルの PATH で `python` が解決できること |
| 同期実行 | `system('python', ...)` は同期なので処理中は SketchUp がフリーズする |
| UV 精度 | cKDTree 転写は近似。素材内シームの UV が多少ズレる場合がある |
| 複数選択 | 現在は `targets.first` のみ処理。複数同時削減は未対応 |
| テクスチャファイル | MTL 参照先のテクスチャ画像が存在しない場合、Python が警告を出すことがある |
| agg=0 禁止 | fast-simplification で agg=0 を指定すると削減が実行されない（ライブラリの挙動） |

---

## テスト方法

```bash
# reducer.py の単体テスト（Python）
cd src/su_poly_reducer/backend
python reducer.py /tmp/input.obj /tmp/output.obj 0.5

# trimesh でスモークテスト
python -c "
import trimesh, fast_simplification
m = trimesh.creation.icosphere(subdivisions=3)
m.export('/tmp/test.obj')
import subprocess, sys
subprocess.run([sys.executable, 'reducer.py', '/tmp/test.obj', '/tmp/out.obj', '0.5'])
"
```

Ruby 側のテストは SketchUp の Ruby Console から：

```ruby
# Plugins > SU Poly Reducer を開いた後
SuPolyReducer.run(0.5)   # ダイアログなしで直接実行可能
```

---

## 開発時のコード修正ポイント

- **削減アルゴリズム変更** → `reducer.py: _simplify_trimesh()`
- **UV 精度向上** → `reducer.py: _transfer_uv()`（将来的に UV 対応 QEM ライブラリに差し替え可）
- **UI 変更** → `main.rb: show_dialog()` の HTML/CSS/JS
- **エクスポート形式追加** → `main.rb: write_obj_local()` と `reducer.py: main()`
- **複数選択対応** → `main.rb: run()` の `targets.first` を全対象にループ
