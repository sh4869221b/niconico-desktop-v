# コメントモデル

`modules/danmaku` は V の標準ライブラリで、コメントのデコード、時刻索引、弾幕の同時表示枠、ユーザー単位の NG、コメント一覧の追従を処理します。

## 取得元

公式スナップショット検索 v2 が公開しているコメント関連フィールドは、最新コメント本文 `lastResBody`、件数 `commentCounter`、最終コメント日時 `lastCommentTime` です。再生位置と発言者キーを含むコメント一覧をデスクトップクライアントから取得できる公式仕様は確認できませんでした。[公式スナップショット検索ガイド](https://site.nicovideo.jp/search-api-docs/snapshot)

NII はドワンゴ提供の過去データを研究用途向けに申請制で配布しています。提供案内ではユーザー ID が削除されており、利用規約には商用目的の利用制限があります。[NII 提供案内](https://www.nii.ac.jp/dsc/idr/nico/nico.html) [ドワンゴの利用規約](https://www.nii.ac.jp/dsc/idr/nico/documents/dwango-comm-policy.html)

取得境界は `CommentSource.load(video_key) !Timeline` です。アプリ向けに許諾された取得仕様が確認できるまで、合成ファイルを `decode_comments` に渡して統合します。合成 JSON はこのモジュールのローカル形式です。

## UI への接続

V の探索パスに `./modules` を追加します。読み込みとデコードはワーカーで実行でき、完成した `Timeline` を UI に渡せます。各プレーヤーの `Player` は UI スレッドで所有します。複数ウィンドウでは、同じ読み取り専用の `Timeline` を別々の `Player` に渡せます。

```v
import danmaku
import os

fn sample_player() !danmaku.Player {
	payload := os.read_file('modules/danmaku/fixtures/synthetic.json')!
	timeline := danmaku.decode_comments(payload)!
	return danmaku.new_player(timeline)
}
```

- 再生位置の更新とシークで `player.seek(position_ms)` を呼びます。`Frame.active` のスタイル、領域内のレーン番号、`progress()` を描画に使います。本文はプレーンテキストとして描画します。
- `list_count()` と `list_comment(index)` で一覧を構築し、`Frame.list_cursor` が示す行に追従できます。手動スクロールでは `set_follow(false)` で追従を止め、必要に応じて `select_list_row(index)` で手動位置を更新します。`set_follow(true)` で現在の再生位置に追従を再開します。
- `set_user_blocked(user_key, true)` で同一キーのコメントを一覧と弾幕から除外し、`false` で解除します。停止中の更新結果は `frame()` で得られます。キーは取得元・動画の範囲で有効な不透明値とし、キーが空の発言はユーザー単位 NG の対象外です。

## デコードと時刻の扱い

| 項目 | 条件 |
| --- | --- |
| JSON | UTF-8、2 MiB・10,000行まで、配列・行オブジェクト・コマンド配列の最大3階層 |
| 行 | `position_ms` は0〜86,400,000の符号なし十進整数。必須の `text` は空文字を除く512バイト・8行まで |
| 任意のキー | `user_key` は ASCII 英数字と `_`、`-`、`.`、`:`を許容し、64バイトまで。`commands` は16個までで各24バイト |
| 構文 | キー名は `position_ms`、`text`、`user_key`、`commands` のリテラルに限定し、重複を拒否。本文は改行以外の制御文字と双方向制御文字を拒否 |
| NG | 1プレーヤーあたり2,048キーまで。大文字・小文字を区別 |

`user_key` と `commands` の欠落・`null` は空として扱います。行が壊れていればバッチ全体をエラーにし、エラーに入力内容を含めません。時刻による昇順で、同時刻は入力順です。

基本コマンドは `naka`、`ue`、`shita`、`small`、`medium`、`big`、10色の基本色名、`#RRGGBB` です。同じ種類は最後に解釈できた指定を採用し、既定値は流れる・中・白です。未知のトークンは読み飛ばします。

NG適用後、画面の通常・上・下をそれぞれ12・4・4レーンとして、到着順に空きレーンを割り当てます。表示は通常4秒、固定3秒で、開始を含み終了を含みません。枠に入らなかったコメントも一覧に残ります。シークでは時刻索引を二分探索し、その時点の弾幕と追従行を再計算します。追従を停止した行がNGで消えた場合、カーソルは未選択になります。固定時間とレーン数はこのクライアントの表示モデルです。文字幅と領域間の描画は UI 側が設定します。

## 検証

```sh
v test modules/danmaku
v -os windows -check -shared modules/danmaku
v -prod -d danmaku_bench modules/danmaku/performance_test.v
```

性能計測は10,000件の合成データで5回繰り返します。逆順入力のデコード・整列、20,000回の時刻移動、密集区間のNG再索引40回、全件NG後の20,000回の時刻移動を別々に測定します。

Codex Cloud の Linux x86_64 と V 0.5.2 `26dcf9e` の最適化ビルドで、5回の計測範囲はデコード・整列39.9〜47.4 ms、時刻移動38.2〜67.1 ms、密集区間の再索引4.7〜6.4 ms、全件NGの時刻移動0.157〜0.170 msでした。計測範囲はモデル処理です。
