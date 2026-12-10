# V 0.5.3 の開発環境

`dev/v0.5.3` は公式 V 0.5.3 の `c53fad065b549fcb50406f59aeea1b1c320541af` と、公式 `vlang/ui` の `1042ba31b0d4b07eca0b221f58bcc5940a2307f8` を使います。セットアップは公式 ZIP の SHA-256 を照合し、UI のコミットを確認して付属の互換パッチを適用します。Windows では付属の隔離手順が HLSL の変更前後の SHA-256 も照合します。 [公式 V 配布](https://github.com/vlang/v/releases/tag/0.5.3) · [公式 UI の固定リビジョン](https://github.com/vlang/ui/commit/1042ba31b0d4b07eca0b221f58bcc5940a2307f8)

## Linux x64

Python 3.11以降、Git、unzip、GCC、X11・EGL・OpenGL の開発ヘッダーを用意します。Ubuntu のパッケージ一覧は [CI スモーク](../.github/workflows/v-ci-smoke.yml) にあります。リポジトリのルートで次を実行します。

```sh
python3 -B tools/toolchain/development.py setup
python3 -B tools/toolchain/development.py build --output build/niconico-desktop-v
NICONICO_UI_FONT=/path/to/NotoSansCJKjp-Regular.otf ./build/niconico-desktop-v --fixture
```

## Windows x64

Python 3.11以降、Git、x64 MinGW-w64 GCC を用意し、現在の PowerShell セッションから `gcc -dumpmachine` が `x86_64-w64-mingw32` を返すようにします。セットアップはコンパイラ、UI、キャッシュを `.toolchain/v0.5.3` の下に置きます。ビルドはその配布物の `v.exe` を直接起動します。

```powershell
python -B tools/toolchain/development.py setup
python -B tools/toolchain/development.py build --output build/NiconicoDesktopV.exe
$env:NICONICO_UI_FONT = 'C:\Fonts\NotoSansCJKjp-Regular.otf'
& .\build\NiconicoDesktopV.exe --fixture
```

両 OS で、すでに取得した公式 ZIP は `setup --archive <zip>` で渡せます。別の新しい隔離先を使う場合は、各コマンドの `setup`、`build`、`v` の前に `--root <directory>` を指定します。フォントは単一フェイスの日本語 OTF または TTF を指定します。 [Noto Sans CJK JP](https://github.com/notofonts/noto-cjk/tree/Sans2.004/Sans/OTF/Japanese)

## Windows D3D11 の再現

通常のビルドはプラットフォームの既定描画方式を使います。Windows の既定 OpenGL では、以前のホスト上の画面試験で終了コード 139 が観測されました。D3D11 を選ぶ場合は、検証済みの HLSL を使う同じ隔離環境で明示します。 [Windows の表示測定](media/windows-local-presentation.md)

```powershell
python -B tools/toolchain/development.py build --d3d11 --output build/NiconicoDesktopV-D3D11.exe
& .\build\NiconicoDesktopV-D3D11.exe --local-video
```

Windows CI は D3D11 でローカル MP4 と合成 HLS、WebView2 のオフライン画面を検査します。Linux では検索・一覧のウィンドウを使用できます。

```sh
python3 -B tools/toolchain/development.py v -- -cc gcc test modules
python3 -B tools/toolchain/development.py v -- -cc gcc test cmd/niconico-desktop-v
```

## vlang/gui ローカルプレイヤーの試験ビルド

試験ビルドは V 0.5.3 `c53fad065b549fcb50406f59aeea1b1c320541af` のまま、`vlang/gui` `3893fbf085a687fe57c03f493675bb53ed7399d5` と `vlang/vglyph` `408aed5bb51be452f48e5bacc223dc86c2e9ed4b` を隔離します。付属差分は既存テクスチャの描画と日本語フォント登録を追加し、Sokol の C イベントを V のイベントへフィールド単位でコピーします。入力欄はフレームの途中でも編集済みの文字列を参照します。GUI のライセンスは MIT です。vglyph は README とモジュール情報で MIT を宣言しています。 [GUI の MIT ライセンス](https://github.com/vlang/gui/blob/3893fbf085a687fe57c03f493675bb53ed7399d5/LICENSE) · [vglyph のライセンス表示](https://github.com/vlang/vglyph/blob/408aed5bb51be452f48e5bacc223dc86c2e9ed4b/README.md#license)

Windows の上流検証手順は MSVC、vcpkg の Pango／FreeType、既定 OpenGL を使用します。この枝の D3D11 試験は従来の x64 GCC を明示し、分離したテキスト用ライブラリを使用します。依存環境と実行結果は試験 CI のログを参照してください。 [公式 Windows 手順](https://github.com/vlang/gui/blob/3893fbf085a687fe57c03f493675bb53ed7399d5/docs/WINDOWS.md) · [試験ワークフロー](../.github/workflows/v-gui-player.yml)

```powershell
python -B tools/toolchain/development.py --root .toolchain/v0.5.3-gui setup --gui-player
python -B tools/toolchain/development.py --root .toolchain/v0.5.3-gui build --gui-player --d3d11 --output build/NiconicoDesktopV-GUI.exe
& .\build\NiconicoDesktopV-GUI.exe --local-video 'C:\Videos\local.mp4'
```

このビルドの `--local-video` は vlang/gui を使います。検索、一覧、公式 WebView2 ログインは既存画面です。Linux では Pango、FreeType、Fontconfig、HarfBuzz、FriBidi、D-Bus の開発パッケージが必要です。Linux の画面検査は合成 RGBA、日本語の弾幕と入力操作に加え、通常起動でのキーワード検索と動画 ID 詳細を合成応答で確認します。Windows の文字イベント試験は日本語文字を含みます。IME の変換候補と確定には Windows の日本語入力環境での検証が必要です。

### 検索結果からの配信再生を試す

同じ Windows x64 D3D11 ビルドを `NiconicoDesktopV-GUI.exe --gui-stream` で起動すると、公式 `vlang/gui` の検索・結果・動画詳細が開きます。タイトルは詳細、サムネイルは再生を開きます。一覧を矢印キーで移動した場合は Enter で詳細、Space で再生します。詳細の「戻る」で選択とスクロール位置を復元します。配信許可、WebView2 セッション、上流 HLS は検索画面側の既存経路が管理します。プレイヤーは別窓で Media Foundation の映像・音声とコメントを処理します。画質切替では同じ窓を使います。通常起動では従来の画面を使います。[MyGo と比較した動作](mygo-parity.md)

試験カタログの「設定」では公式ログイン操作と使用中の再生方式を確認でき、「保存検索」では同じローカルライブラリから条件を復元できます。[設定と保存検索の検証手順](gui-shell-migration.md)

プレイヤーの匿名パイプへ渡るのは期限付きループバック中継、表示情報、正規化済みコメント、再生制御です。Windows の起動時は子に渡すハンドルをこの2本に限定します。視聴許可・アカウント・上流の URL や Cookie を扱うのは検索画面側です。切替世代ごとに中継を止め、旧世代の取得結果を切り離します。追従 OFF の一覧位置は、動画とコメント一覧が同じときに復元します。

Windows CI ではループバック上の合成 HLS と視聴許可の拒否を使います。実ログイン、実配信、物理音声はこの試験の範囲外です。
