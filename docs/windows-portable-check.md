# Niconico Desktop V Windows x64 確認用ビルド

展開先の `SHA256SUMS.txt` と Actions の SHA-256 を確認します。フォントと公式 WebView2 ローダーを EXE と同じ場所に置いたまま、展開先の PowerShell から以下を実行します。管理者権限は不要です。

```powershell
Get-Content .\SHA256SUMS.txt | ForEach-Object {
    $hash, $file = $_ -split '  ', 2
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash -ine $hash) { throw $file }
}
.\NiconicoDesktopV.exe --portable
```

この起動方法では検証用ライブラリは `%LOCALAPPDATA%\NiconicoDesktopV-Portable`、永続 WebView2 プロファイルは `%LOCALAPPDATA%\NiconicoDesktopV-WebView2-Portable` です。通常の V 版や MyGo のプロファイルを開きません。同じ Windows ユーザーで再起動するとこの検証用プロファイルを引き継ぎます。WebView2 Evergreen Runtime と Windows 標準の Media Foundation が必要です。欠けている場合は、その状態を記録してください。

1. 最初はゲストのまま、検索から視聴可能な公開動画を選んで再生します。映像、再生時刻、一時停止・再開、シーク、画質変更、コメントのタイミング、停止を確認します。視聴権限の表示と通信エラーを区別してください。
2. 必要なら本人が専用ウィンドウのニコニコ公式画面でログインし、アプリを終了して同じコマンドで再起動します。ログイン状態、視聴できる画質とコメントの同期を確認します。「アカウント」からログアウト・切り替えた場合は、以前のプレイヤーとコメントが残らないことも確認できます。
3. 物理環境での音は本人が確認してください。再生時刻が進むことや AAC トラックの有無は、音声が聞こえた結果と分けてください。画面やログを共有する場合は、アカウント情報、Cookie、配信 URL を含めないでください。

`BUILD.txt` にソースコミットを、同梱のライセンス一覧に依存物のライセンスを記録しています。検証ビルドに FFmpeg やテスト用素材は含まれません。
