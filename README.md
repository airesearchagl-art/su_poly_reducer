# SU Poly Reducer

SketchUp 用ワンクリック QEM（Quadric Error Metrics）ポリゴン削減プラグイン。  
Google 3D Tiles などの大規模・マルチマテリアルモデルを Python バックエンド経由で軽量化します。

---

## 特徴

| 機能 | 詳細 |
|------|------|
| **ワンクリック操作** | HtmlDialog のスライダーで削減率を指定して「実行」するだけ |
| **QEM 削減** | fast-simplification による高品質 Quadric Error Metrics |
| **マルチマテリアル対応** | `usemtl` グループごとに独立 QEM → マテリアル境界の UV シームを完全保持 |
| **UV 保護** | cKDTree 最近傍転写で素材内シームの引き伸ばしを抑制 |
| **位置保証** | `model.definitions.load` + `add_instance(transform)` で再配置時のズレなし |
| **Undo 対応** | 削除・インポート・再配置を 1 操作にまとめ `purge_unused` でクリーンアップ |

---

## 動作環境

| コンポーネント | バージョン |
|--------------|-----------|
| SketchUp | 2020 以降（HtmlDialog / `definitions.load` 対応） |
| Ruby | 2.7 以降（SketchUp 内蔵） |
| Python | 3.9 以降 |
| OS | Windows 10/11・macOS 12 以降 |

---

## インストール

### 1. Python 依存ライブラリ

```bash
pip install -r src/su_poly_reducer/backend/requirements.txt
```

インストールされるライブラリ：

```
trimesh          # メッシュ処理
scipy            # cKDTree（UV 転写）
fast-simplification  # QEM 実装（VTK ベース）
```

### 2. SketchUp プラグインの配置

`src/` 以下を SketchUp の Plugins ディレクトリにコピーします。

**Windows:**
```
%APPDATA%\SketchUp\SketchUp <version>\SketchUp\Plugins\
```

**macOS:**
```
~/Library/Application Support/SketchUp <version>/SketchUp/Plugins/
```

コピーするファイル構成：

```
Plugins/
├── su_poly_reducer.rb
└── su_poly_reducer/
    ├── main.rb
    └── backend/
        ├── reducer.py
        └── requirements.txt
```

### 3. PATH の確認

SketchUp から `python` コマンドが呼び出せることを確認します。

```bash
python --version   # Python 3.9 以上
python -c "import trimesh, fast_simplification; print('OK')"
```

---

## 使い方

1. SketchUp でポリゴン削減したい**グループ**または**コンポーネント**を選択
2. メニュー **Plugins > SU Poly Reducer** をクリック
3. スライダーで **残すポリゴンの割合**（1%〜99%）を設定
4. **「実行」** ボタンをクリック
5. 処理完了後、ダイアログが自動で閉じて軽量化されたモデルが元の位置に配置されます

> **注意：** 処理中は SketchUp が数秒フリーズします。  
> ダイアログに「軽量化処理中...」とスピナーが表示されたら正常動作中です。

---

## アーキテクチャ

```
SketchUp (Ruby)                         Python backend
───────────────────────                 ──────────────────────────────
main.rb
  ├─ HtmlDialog ─────(ratio)──────────► reducer.py
  │    └─ スピナー表示                    ├─ trimesh.load(process=False)
  │                                       │    Scene  → _reduce_scene()
  ├─ write_obj_local()                    │    Trimesh → _simplify_trimesh()
  │    └─ collect_faces()                 │
  │         MESH_UVQ_FRONT(1)            ├─ fast_simplification.simplify(agg=3)
  │         UVQ→UVで正規化               ├─ cKDTree UV 最近傍転写
  │         ネスト再帰走査                └─ output.obj + .mtl (マテリアルあり)
  │              ↓
  │         input.obj ──────────────►
  │                                                    ↓
  └─ model.definitions.load(output.obj)
       model.entities.add_instance(defn, original_transform)
       inst.material = saved_material
       model.definitions.purge_unused
       model.commit_operation
       dlg.close
```

### データフロー（1 回の実行）

```
選択エンティティ
  → [Ruby] Transformation 保存 / マテリアル退避
  → [Ruby] ローカル座標系 OBJ + UV (vt) 書き出し
  → [Python] trimesh でロード（Scene or Trimesh）
  → [Python] マテリアル境界ごとに独立 QEM + UV cKDTree 転写
  → [Python] output.obj (+ .mtl) 保存
  → [Ruby] definitions.load → add_instance(original_transform)
  → [Ruby] material / back_material 引き継ぎ
  → [Ruby] purge_unused → commit_operation → dlg.close
```

---

## ファイル構成

```
su_poly_reducer/
├── README.md
├── CLAUDE.md                          # Claude Code 向けコードベース仕様書
├── .gitignore
└── src/
    ├── su_poly_reducer.rb             # ローダー・SketchupExtension 登録
    └── su_poly_reducer/
        ├── main.rb                    # HtmlDialog・パイプライン・OBJ 書き出し
        └── backend/
            ├── reducer.py             # Python QEM バックエンド（フェーズ 6）
            └── requirements.txt       # Python 依存関係
```

---

## 開発フェーズ履歴

| フェーズ | 内容 |
|---------|------|
| 1 | パイプライン開通（OBJ 往復 MVP） |
| 2 | QEM 実装（trimesh + fast-simplification） |
| 2.5 | `definitions.load` + `add_instance`・ネスト再帰走査 |
| 3〜4 | UI ブラッシュアップ（スピナー・自動クローズ・エラー復帰） |
| 5 | UV 座標エクスポート（UVQ 正規化）・マテリアル引き継ぎ |
| 6 | マルチマテリアル対応・UV シーム保護（cKDTree 最近傍転写） |

---

## ライセンス

MIT License © 2026 airesearchagl-art
