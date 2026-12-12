# Windows のニコニコ公式ログイン

通常画面の「公式ログイン」と「アカウント」は専用WebView2ウィンドウを開きます。
初期表示はニコニコ公式のログインまたはアカウント設定画面です。トップレベル遷移は
公式アカウントと動画のHTTPSホストに限定します。アプリはフォームの入力を取得せず、
Webメッセージ、ホストオブジェクト、ポップアップ、ダウンロード、デバイス権限を無効にします。

通常のWebView2プロファイルはWindowsのLocalAppData内にある
`NiconicoDesktopV-WebView2` です。既存のMyGoや他のブラウザーのプロファイルには
アクセスしません。ログイン状態はニコニコのアカウント情報応答で確認します。
適格なCookieはメモリ内だけで扱い、ニコニコの固定されたアカウント確認と視聴許可の
HTTPS入口だけに送ります。WebView2が管理するプロファイルとは別に保存しません。

確認は起動、手動の「再確認」、「公式ログイン」を押したとき、公式アカウント画面から戻った直後です。ログイン済みの場合は既存の状態を表示します。ログイン・
アカウント画面を開くと、旧セッションの配信・コメントを取り除き、以前の非同期結果を
無効にします。画面を閉じた場合も現在のプロファイルを確認し直します。ログイン済みの
初回視聴情報要求で401が確認された場合は再ログインを案内します。一般の403、権限不足、
通信障害と配信期限切れは個別に扱います。アカウントを定期確認するタイマーはありません。

## Windows x64 の開発ビルド

```powershell
python -B tools/toolchain/development.py setup
python -B tools/toolchain/development.py build --d3d11 --output build/NiconicoDesktopV.exe
```

ビルドはSHA-256を固定したMicrosoft WebView2 SDKを準備し、x64ローダーを
実行ファイルの隣に配置します。通常のアプリはインストール済みのWebView2 Runtimeを
使用します。診断用の `official_signin_probe` ビルドだけで使える
`--official-login-check RESULT.txt` は隔離したInPrivateプロファイルと固定ローカルHTML
で起動・描画・削除を確認します。

## MyGoの参照

[専用ログインウィンドウ #185](https://github.com/sh4869221b/niconico-desktop-mygo/pull/185)
[アカウント切替時の非公開データ破棄 #186](https://github.com/sh4869221b/niconico-desktop-mygo/pull/186)
[定期確認の廃止 #133](https://github.com/sh4869221b/niconico-desktop-mygo/pull/133)
[Microsoft WebView2 ユーザーデータフォルダー](https://learn.microsoft.com/en-us/microsoft-edge/webview2/concepts/user-data-folder)
