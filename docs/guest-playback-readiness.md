# ゲスト再生の接続状況

公開されている統合済み `1af72b882332d6a58abae33889aab4805e8ef954` を起点に確認した。通常起動の公開検索と動画詳細は動作する。公開動画をネイティブ再生する処理は配信情報の取得前で止まる。公開画面の再生ボタンは無効のままで、表示を「配信未接続・形式未確認」にした。

## 通常起動で確認できる範囲

| 実際の入口 | 到達する処理 | 配信形式について分かること |
| --- | --- | --- |
| キーワードまたはタグで検索 | `run_search` → `load` → `search_snapshot` | 公式の日次索引のメタデータ |
| 動画IDや公式共有URLを入力 | `submit_search` → `open_resource` → `snapshot_video` | IDを照合した同じ索引の詳細 |
| 公開の検索結果・詳細から再生 | `refresh_details` が再生ボタンを無効化し、`play_selection` は公開モードで別窓を起動する前に戻る | 配信の認可、プレイリスト、コンテナ、トラック、コーデックは未確認 |
| 合成素材の分離VOD | `--split-vod-player` → `SplitVodPlayback.decode` → `media` | IPv4ループバック上の既知の素材。マスター、レンディション、初期化情報、断片を検査する |

検索クライアントが要求・解析するのはタイトル、概要、タグ、日時など。UIへの変換でも配信位置を渡さない。公式ガイドの `contentType` は `long` または `short` の動画区分。配信プロトコル、マニフェスト、コンテナ、トラック、コーデックの欄は確認できなかった。 [スナップショット検索 v2 公式ガイド](https://site.nicovideo.jp/search-api-docs/snapshot)

ドワンゴの非ログイン視聴の案内は公式ブラウザ上での再生を説明している。V版の公開クライアントに適用できるネイティブ配信契約は確認できず、実動画の形式集計は未実施。動画ページ、実際の配信URL、動画データにアクセスせず、公開ガイドからフィールド名だけを確認した。 [ドワンゴの非ログイン視聴案内](https://dwango.co.jp/news/6952315457164751125/) [V版の公開サービス契約](public-service-contract.md)

## 合成検証での切り分け

この試験では通常起動のGUIに、ループバックの試験用HTTPSプロキシからキーワード検索とID詳細の合成応答を渡した。応答に未知の配信形式とマニフェストの欄を追加しても、表示されたのはメタデータだけだった。再生ボタンを操作した後の観測では、プレイヤーの起動も配信要求も発生しなかった。プロキシは試験対象の検索・詳細要求にだけ応答し、実サービスには中継しない。

`verify_formats.py` は新しいサービス応答のスキーマを作らず、既存の分離VOD検査用バイナリに合成の応答・マップを渡す。拒否理由とPCM・映像の出力が空であることを検査する。

| 合成入力 | 確認した境界 |
| --- | --- |
| HTML、保護指定のあるHLS、初期化マップがないプレイリスト | clear fMP4のHLS検査で拒否 |
| 独立した音声レンディションがないマスター | 分離構成の選択で拒否 |
| MP4以外のデータ、MP4初期化情報の不足、映像・音声をまとめた初期化情報、選択した役割と異なる単一トラック | MP4初期化の解析または分離トラック検査で拒否 |
| 合成の `hvc1`／`Opus` サンプルエントリ | 対応外として拒否 |
| マスターのCODECS宣言と実際のAVC／AAC初期化情報が矛盾 | 選択した初期化情報とデコーダーの検査が根拠。宣言だけでは形式は確定しない |

最後のケースは、マニフェスト上の宣言だけでは再生可否を決められないことを確認するもの。ネイティブの実動画互換性を判断する段階では、公開クライアントが利用できる配信契約と、選択したレンディションのマニフェスト・初期化情報が必要になる。さらに既存デコーダーの範囲に収まるかは実際の復号条件で決まる。

## 再現

V 0.5.2 `7647ce1`、公式 `vlang/ui`
`2f6fd14e67cf3da8cae1dff162493b762ffc8289` を使用する。LinuxのGUI試験はXvfb、xdotool、ImageMagickの `import`、Tesseractの英語モデル、OpenSSL、`ps`、日本語フォントを使う。英字の合成タイトルを画像から識別し、プレイヤー子プロセスと配信要求が発生しないことを確認する。

```sh
work=$(mktemp -d)
vpath="$PWD/modules|@vlib|@vmodules"
v -prod -cc gcc -cflags '-fno-lto' -d demo_audio -d stream_trace \
  -d builtin_writeln_should_write_at_once -path "$vpath" -o "$work/player" cmd/niconico-desktop-v
v -prod -cc gcc -cflags '-fno-lto' -path "$vpath" \
  -o "$work/probe" tests/standard_vod/probe
python3 -B tests/guest_readiness/gui_smoke.py "$work/player" /path/to/japanese-font.otf
python3 -B tests/standard_vod/verify_formats.py "$work/probe"
python3 -B tests/standard_vod/verify.py --stream "$work/probe"
python3 -B tests/standard_vod/verify_seek.py "$work/probe"
```

既存の合成GUI回帰は [分離VOD固定点シークの手順](media/split-vod-gui-seek.md) を使う。Windows CIでは公式UI付きx64ビルド、合成形式の拒否、分離VODとシークの非対話試験を実行する。ゲストGUIの操作確認はLinuxで行う。
