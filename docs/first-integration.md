# 初回統合の動作確認

通常起動では公式スナップショット検索 API を使う。キーワード検索と完全一致タグ検索の先頭32件、総件数、選択した動画の公開詳細を表示する。ログイン状態は「未接続」と表示し、マイリスト操作は合成フィクスチャで利用できる。公開検索にはアカウントや Cookie が不要。 [公式スナップショット検索 API](https://site.nicovideo.jp/search-api-docs/snapshot)

検索と詳細はそれぞれ一つのワーカーで取得する。新しい要求が待機中の要求を置き換え、遅れて届いた応答は画面に反映しない。画面上の取得期限は9秒。取得中、0件、タイムアウト、通信失敗、公開情報なし、アクセス拒否、レート制限を表示し分ける。詳細の取得中や失敗時には、検索応答に含まれる概要を表示する。

合成フィクスチャは `--fixture` で明示的に起動する。公開検索の失敗からフィクスチャへの自動切り替えは行わない。Windows の直接通信には V 標準の SChannel 経路を使用する。`https_proxy` または `HTTPS_PROXY` に匿名 HTTP プロキシが指定された場合は、CONNECT の上で元のホストの TLS 証明書を検証する。追加の信頼 CA は `SSL_CERT_FILE` で指定できる。IPv4/IPv6 の直接通信やプロキシの実機試験は Windows 側で別途行う。

## ビルド

[V 0.5.2 と公式 UI の固定手順](native-ui.md#固定したツールチェーン)に従って `VMODULES` を設定し、日本語 OTF フォントを出力先に置く。リポジトリルートから Linux で実行する。

```sh
mkdir -p build
v test modules/app modules/niconico modules/media
v -path "$PWD/modules|@vlib|@vmodules" -cc gcc cmd/niconico-desktop-v/player_test.v
v -path "$PWD/modules|@vlib|@vmodules" -cc gcc -o build/niconico-desktop-v cmd/niconico-desktop-v
./build/niconico-desktop-v
./build/niconico-desktop-v --fixture
```

Windows x64 向けは Linux 上の MinGW-w64 GCC でビルドする。実行先には同じ日本語フォントを置く。

```sh
v -path "$PWD/modules|@vlib|@vmodules" -os windows -cc x86_64-w64-mingw32-gcc -cflags '-static' -o build/NiconicoDesktopV.exe cmd/niconico-desktop-v
```

## Linux GUI の確認項目

2026年12月2日に Xvfb と X11 キー入力で確認した。公開キーワード検索は総件数154件・表示32件で、選択した動画の詳細の取得が完了した。合成の検索語によるキーワード・タグの0件、到達不能な接続、応答を保留した接続も個別に確認した。

- 通常起動で公開モードを確認する。存在しない合成検索語の 0 件と、公開イベントで告知された動画を含む検索の成功を区別する。行を選び、「詳細・取得中…」から「動画詳細」に切り替わることを確認する。
- 到達不能なプロキシで通信失敗が表示されることを確認する。応答を保留するローカルテスト用接続で、期限後の表示がタイムアウトに変わることを確認する。
- フィクスチャの「夜明けのピアノ」を開くと、同じ実行ファイルの子プロセスが公式 UI で再生窓を表示する。「春の街を歩く」の行を選ぶと同じ窓でタイトルが切り替わる。再生窓を閉じ、一覧が残ることと、次に開く操作で再生窓が再作成されることを確認する。
- 合成再生は H.264 Baseline I_PCM の 16×16 静止画1枚の復号と描画、AAC-LC 48 kHz モノラル無音1024サンプルの PCM 復号を行う。PCM の音声デバイス出力は未実装。一般動画では「一般動画の再生は未対応です」と表示する。
