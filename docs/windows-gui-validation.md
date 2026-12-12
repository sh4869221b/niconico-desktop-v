# Windows での GUI 検証

Windows x64 の GUI 検証 ZIP を [対象コミットの Actions 実行](https://github.com/sh4869221b/niconico-desktop-v/actions/workflows/v-gui-player.yml?query=branch%3Afeat%2Fv-gui-player-parity-20261211) から取得します。実行の Summary にある ZIP の SHA-256 を `Get-FileHash -Algorithm SHA256 .\NiconicoDesktopV-GUI-win-x64-<commit>.zip` で照合し、展開後の `BUILD.txt` のコミットを記録します。Microsoft Edge WebView2 Runtime が入った Windows 10 または 11 x64 を使います。

1. オフラインの画面確認は `Run-Isolated.cmd`、ローカル MP4 は `Run-Local.cmd` を使います。音の入った手元のテスト用 MP4 を開き、普通に聞こえること、一時停止とミュートで止まること、解除後に戻ることを確認します。F11、Esc と、シーク後に再生を再開できることも確認します。
2. 公開配信の確認は、普段のアカウントとは別の新しい Windows テストユーザーで行います。そのユーザーで `Run-GUI.cmd` を起動します。展開先の変更だけでは、Windows ユーザーのライブラリと WebView2 プロファイルは分離されません。
3. Microsoft IME で日本語の検索語を変換し、候補を確定します。確定した文字列でキーワードとタグ検索を試し、変換確定の Enter が別の操作まで実行しないかを確認します。
4. 公開ゲストで再生できる動画を検索結果から開きます。映像、音、音量、ミュート、再開、シーク、弾幕を確認します。投稿者の投稿動画を詳細から開ける場合は、戻る操作で詳細、その次に元の検索結果へ戻れることを確認します。ログインや状態移行を伴う確認は別の試験です。
5. Windows の版、コミット、起動方法、再現手順、映像と音の観測結果を記録します。セッション情報やプロファイルの中身は記録しません。

CI では合成素材の画面、音声トラック、合成のアカウント状態を確認します。物理出力の聴取、実配信、日本語 IME の変換確定、公式ログインはこの手順で確認する項目です。
