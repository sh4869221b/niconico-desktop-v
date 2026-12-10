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
