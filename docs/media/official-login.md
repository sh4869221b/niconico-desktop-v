# Windows のニコニコ公式ログイン

開発ブランチは `feat/v053-official-login-20261209` です。通常検索画面の
「公式ログイン」から Windows x64 の専用 WebView2 ウィンドウが開きます。
最初の URL は `https://account.nicovideo.jp/login` です。トップレベル遷移は
ニコニコ公式アカウントと動画の HTTPS ホストに限り、ポップアップ、ダウンロード、
デバイス権限とアプリへの Web メッセージを無効にします。

Microsoft WebView2 Runtime を使います。InPrivate コントローラーには起動ごとに
Windows の LocalAppData で新しく作った V 専用のフォルダーを割り当てます。
専用ウィンドウを閉じるか、起動元アプリを閉じると WebView2 を閉じます。
ブラウザー終了後にそのフォルダーを削除し、失敗を検出した場合はエラーを返します。
アプリはページ内の入力、Cookie、ページ本文を取得しません。公式画面から戻っても
アプリはログイン済みと表示しません。再起動をまたいだ保持と、プロバイダーでの
ログアウト・アカウント切替の検証は残っています。

## Windows x64 の開発ビルド

```powershell
python -B tools/toolchain/development.py setup
python -B tools/toolchain/webview2.py --output build
python -B tools/toolchain/development.py build --d3d11 --output build/NiconicoDesktopV.exe -- -d official_signin
```

WebView2 のセットアップは Microsoft 公開 SDK の SHA-256 を検証し、MinGW 用の
ヘッダーと x64 ローダーだけを配置します。既存ツールチェーンと公式 UI の固定版を
使います。アプリのフォントとスタート手順は README を参照してください。
`official_signin_probe` を追加した診断ビルドでは `--official-login-check RESULT.txt` が
ローカル HTML で InPrivate 起動・ページ読み込み・クリーンアップを試します。

## MyGo と検証範囲

| 項目 | V の状態 |
| --- | --- |
| 公式の独立ログイン画面 | WebView2 で実装、プロファイルはV専用 |
| 再確認の契機・エラー分類 | 起動、手動、公式画面からの復帰を契約試験。ログイン済みの初回再生・自分のマイリストでプロバイダーが認証切れを確定した場合だけ、状態を消去して案内する方針。一般403・権限不足・配信URL期限・通信障害は別 |
| 認証済みの状態表示・期限確認・個人マイリスト | アカウント状態を裏付けるプロバイダー連携が未接続。定期アカウント確認はありません |
| Windows 通常画面からローカル MP4 | Media Foundation の別入口。認証なし |
| 認証なしの配信 | 既存のローカル素材・ループバック専用経路。Media Foundation のネットワーク入力は未接続 |
| 認証済み動画・画質・コメント | 視聴許可・画質一覧・認証済み配信とコメント取得の連携が未接続 |
| 検索 | 匿名 Snapshot 検索と公開動画メタデータ取得。公式画面のセッションを読み取りません |

MyGo はユーザー確認と視聴許可取得を別の段階として処理します。現時点の V に
状態確認や許可取得のプロバイダー契約がないため、WebView2 から外部に Cookie を
渡さず、連携の状態は未接続と表示します。

[MyGo #133](https://github.com/sh4869221b/niconico-desktop-mygo/pull/133)
[Microsoft WebView2 ユーザーデータフォルダー](https://learn.microsoft.com/en-us/microsoft-edge/webview2/concepts/user-data-folder)
[Microsoft WebView2 InPrivate コントローラー](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/win32/icorewebview2controlleroptions)
