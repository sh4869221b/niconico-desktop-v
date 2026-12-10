# Niconico Desktop V の GUI 検証版

Windows 10 または 11 の x64 版と Microsoft Edge WebView2 Runtime が必要です。ZIP をフォルダーに展開し、`Run-GUI.cmd` を開いてください。公式 `vlang/gui` の D3D11 版が `--gui-stream` で起動します。

検索と登録一覧は通常のライブラリ保存先 `%LOCALAPPDATA%\NiconicoDesktopV` を使います。ログイン操作は設定から開く公式 WebView2 画面にあります。配信再生には Windows Media Foundation を使います。

`BUILD.txt` はソースのコミットとツールチェーン、`SHA256SUMS.txt` は展開されるファイルのチェックサムです。`RUNTIME-SOURCES.txt` と `licenses/` に同梱依存ライブラリの入手先と通知を記録しています。
