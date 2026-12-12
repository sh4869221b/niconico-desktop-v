# ネイティブ UI の実装基盤

このページのツールチェーンは初回の比較記録です。現行のビルドは [V 0.5.3 の開発環境](development.md) を参照してください。

このページは UI 単体ブランチの記録。現在の起動方法は [初回統合の動作確認](first-integration.md) に記載した。

初期画面は合成データのみを表示する。キーワード検索で題名・説明・タグを部分一致、タグ検索でタグ名を完全一致させる。マイリストも同じ合成カタログから表示する。動画を選ぶとプレイヤー表示に移動できる。

## サービス・メディアとの接続点

- 検索サービスには検索方式（キーワードまたはタグ）と UTF-8 の検索語を渡す。結果にはサービス内で安定した動画 ID、題名、説明、タグを含める。マイリストはサービスのリスト ID と動画一覧を返す。初期画面の `app.Video` と `app.SearchMode` が表示に必要な項目を示す。合成 ID は `demo-` で始まり、サービスへのリクエストに使わない。
- 接続時は待機・空結果・失敗を画面に表示する。非同期処理で検索を切り替えた場合は最新の要求に対応する結果だけを UI スレッドに反映する。認証や配信許可はサービス層の責務とし、UI のデータ型に認証情報を入れない。
- プレイヤーを開く操作は選択中の動画 ID を入力とする。接続時は許可済み配信の取得をサービス層が担当する。メディア層は受け取ったデータを V で分離・デコードし、再生状態、時刻、表示可能な映像フレーム、出力可能な PCM を渡す。具体的なフレーム形式と所有権は出力層の実装に合わせて合意する。画面を閉じるか動画を切り替えると、対応する再生処理を停止する。
- 現段階で UI はサービスやデコーダのモジュールを import しない。接続面の関数や型は、実装が揃った時点で具体化する。

## 固定したツールチェーン

| 項目 | リビジョン |
| --- | --- |
| V | [0.5.2](https://github.com/vlang/v/releases/tag/0.5.2) — `7647ce1c6fad63b5578bc07883139906de74b2f8` |
| 公式 `vlang/ui` | [`2f6fd14e67cf3da8cae1dff162493b762ffc8289`](https://github.com/vlang/ui/commit/2f6fd14e67cf3da8cae1dff162493b762ffc8289) — MIT |
| 確認用フォント | [Noto Sans CJK JP Regular、Sans 2.004](https://github.com/notofonts/noto-cjk/tree/Sans2.004/Sans/OTF/Japanese) — SIL Open Font License 1.1 |

`ui` はローカルのモジュールディレクトリへ取得し、上記 SHA に固定する。候補に挙がった `892984f` は V 0.5.2 との描画 API の不一致があり、V `26dcf9e` と組み合わせた Windows 向けビルドでは `C.DestroyWindow` の宣言が衝突した。

アプリの状態管理とウィジェットの組み立ては V で実装した。描画とウィンドウ操作には公式 UI の既定の描画ウィジェット、V 標準の `gg` と Sokol を使い、フォント描画には V 同梱の fontstash/stb が入る。Windows は Win32 と OpenGL、Linux は X11・EGL・OpenGL を使う。V の C バックエンド、標準ランタイム、C コンパイラもビルドに関わる。初期アプリの依存は `ui` と V 標準ライブラリで、配信・デコード・音声出力は未接続。

日本語表示には単一フェイスの OTF または TTF を使う。この組み合わせの fontstash は TTC を直接読み込めない。実行ファイルと同じ場所の `NotoSansCJKjp-Regular.otf` を既定で読む。別の日本語フォントは `NICONICO_UI_FONT` で指定できる。確認用フォントの SHA-256 は `68a3fc98800b2a27b371f2fb79991daf3633bd89309d4ffaa6946fd587f375b5`。フォントは各自が取得する。 [Noto CJK ライセンス](https://github.com/notofonts/noto-cjk/blob/Sans2.004/Sans/LICENSE)

## ビルドと操作確認

Linux では GCC と X11、Xi、Xcursor、EGL、OpenGL の開発パッケージを使う。PATH 上に固定した V を置き、リポジトリのルートから実行する。

```sh
export VMODULES="$(mktemp -d)"
git clone https://github.com/vlang/ui "$VMODULES/ui"
git -C "$VMODULES/ui" checkout --detach 2f6fd14e67cf3da8cae1dff162493b762ffc8289
mkdir -p build
v test modules/app
v -path "$PWD/modules|@vlib|@vmodules" -cc gcc -o build/niconico-desktop-v cmd/niconico-desktop-v
curl -fL https://raw.githubusercontent.com/notofonts/noto-cjk/Sans2.004/Sans/OTF/Japanese/NotoSansCJKjp-Regular.otf -o build/NotoSansCJKjp-Regular.otf
./build/niconico-desktop-v
```

Windows x64 の EXE は Linux 上で MinGW-w64 GCC 14 を使い、以下でクロスビルドした。実行先にも同じ日本語フォントを置く。

```sh
v -path "$PWD/modules|@vlib|@vmodules" -os windows -cc x86_64-w64-mingw32-gcc -cflags '-static' -o build/NiconicoDesktopV.exe cmd/niconico-desktop-v
```

Linux の Xvfb では日本語描画、検索結果、マイリスト、プレイヤーの開閉、820×470 での表示、ウィンドウ終了を確認した。日本語文字は X11 の Unicode キーイベントで入力した。仮想ディスプレイ上の Ctrl+V では検索欄に文字が入らなかった。

1. 起動時に「デモ • ニコニコ未接続」と合成動画 4 件が見える。
2. `音楽` を入力すると、キーワード検索とタグ検索で各 2 件が返る。タグ検索を `音` に変えると 0 件になり、プレイヤー操作が無効になる。
3. `春` をキーワード検索すると「春の街を歩く」が出る。マイリストの 2 件へ移動し、2 行目を選び「プレイヤーを開く」を押すと「紙で作る小さな星」とデモモードの表示が出る。プレイヤーを閉じると同じ項目の詳細に戻る。「動画一覧」で前回の検索結果に戻る。

## 独立した再生窓の検討

現段階では同じウィンドウでプレイヤー表示に切り替える。調査した公式 UI の `child_window` は親の UI・イベント管理を共有し、`Window.close()` は空実装。 [公式 UI の Window 実装](https://github.com/vlang/ui/blob/892984f1961311a0844fd62d40e65504a5b44ae0/window.v#L314)

別方式の小実験では、同じ実行ファイルを `--player` で子プロセスとして起動し、各プロセスに公式の `ui.window` を一つ付けた。Linux で独立した二つのトップレベルウィンドウを表示でき、起動操作を繰り返しても同じプレイヤー窓が残り、閉じる操作でプレイヤー窓だけが消えることを確認した。実アプリへ採用する場合は、既存プロセスに選択動画の変更を渡す IPC と、閉じた子プロセスの終了処理が必要。映像出力には V でデコードした RGBA を動的テクスチャに転送する公式の canvas サンプルが参考になる。 [公式 UI の動的テクスチャ例](https://github.com/vlang/ui/blob/892984f1961311a0844fd62d40e65504a5b44ae0/examples/canvas_plus_gradient_texture.v)

次の受け入れ条件は Windows 10/11 x64 で確認する。

- 日本語 IME で変換を確定でき、その文字列がキーワード検索と完全一致タグ検索に渡る。
- 独立した再生窓の閉じるボタンを押しても、一覧のウィンドウと検索条件が維持される。
- 再生窓が開いている間に別の動画を選ぶと、同じ再生窓で新しい動画に切り替わる。

既存の [MyGo 版](https://github.com/sh4869221b/niconico-desktop-mygo/blob/992d9b6baeba9bc6eb2e04b7d8fe576c9a3365ab/README.md) は機能の比較に使い、今回の UI は仕様から独自実装した。
