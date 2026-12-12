# Niconico Desktop V の GUI 検証版

Windows 10 または 11 の x64 版と Microsoft Edge WebView2 Runtime が必要です。ZIP をフォルダーに展開して使います。公式 `vlang/gui` の D3D11 版です。

* **Run-Isolated.cmd** はオフラインの合成一覧を起動します。検索・一覧の操作用です。保存先を `%LOCALAPPDATA%\NiconicoDesktopV-GUI-Trial\niconico-desktop-v-fixture` に分離します。ログインや配信再生はできません。
* **Run-Local.cmd** はローカル MP4 専用の Media Foundation プレイヤーです。ファイルの絶対パスを入力して Enter を押します。既存のライブラリやアカウントを使わずに、F11、Esc、一時停止、シーク、速度変更を確認できます。
* **Run-GUI.cmd** は通常の `--gui-stream` です。**展開先を変えてもデータは隔離されません**。検索・登録一覧・前回視聴・コメント NG は通常の `%LOCALAPPDATA%\NiconicoDesktopV`、ログインは既存の通常版 WebView2 プロファイルを使います。配信の再生中は、コメントを選択して「ユーザーをNG」で登録し、「NG管理」から解除できます。

`BUILD.txt` はソースのコミットとツールチェーン、`SHA256SUMS.txt` は展開されるファイルのチェックサムです。`RUNTIME-SOURCES.txt` と `licenses/` に同梱依存ライブラリの入手先と通知を記録しています。
