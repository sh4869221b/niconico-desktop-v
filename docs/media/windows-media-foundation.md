# Windows の Media Foundation ローカル再生

主画面の「ローカル動画」または `--local-video [絶対MP4パス]` から、既定の Media Foundation プレイヤーを開きます。Windows x64 のローカル NTFS 上にある上限64 MiBの通常MP4を扱います。既存のパス検証はドライブ文字から始まる ASCII の絶対パスだけを受け付けます。選んだファイルは安全なハンドル経路で読み、Media Engine にメモリ内のバイトストリームを渡します。

`--local-video --backend=media-foundation` で再生方式を明示できます。対応外のOSで Media Foundation を明示した場合や、OS側で Media Foundation が使えない場合は失敗理由を表示します。独自復号を使う `--backend=pure-v` と `--local-split-vod` は移行前の履歴にあります。 [HLS と fMP4 の解析](README.md)

Media Engine が音声と映像を同期させ、コメント時計は同じ `GetCurrentTime` を読みます。停止は Media Engine を閉じ、再生し直すと選択したファイルの先頭から開きます。初期実装の映像は D3D11 テクスチャから640×360のプレビューに転送し、V UIへ表示用に渡します。WARPを使用した場合は検証ログに記録します。

MyGoの公開実装からは、Media Engineの再生時計を映像・コメントで共有し、初期化エラーを明示する設計を参考にしました。通常の配信再生では下記の視聴許可と中継を追加します。

- [Media Engine の時計](https://learn.microsoft.com/en-us/windows/win32/api/mfmediaengine/nf-mfmediaengine-imfmediaengine-getcurrenttime)
- [映像フレームの取得判定](https://learn.microsoft.com/en-us/windows/win32/api/mfmediaengine/nf-mfmediaengine-imfmediaengine-onvideostreamtick)
- [MyGo の Media Foundation 実装](https://github.com/sh4869221b/niconico-desktop-mygo/blob/fb31ef973b8b599e60b7141edc0955b2f924e3de/dependencies/mygo/ui/video/mf_windows.go)

## 検索結果からの再生

Windows x64の通常画面で動画を選び「再生」を押すと、ニコニコの視聴情報から
利用可能な音声・映像トラックを選択し、HLS視聴許可を要求します。「配信画質」で
自動・軽量・高画質を切り替えられます。軽量と高画質はサービスの品質レベルに従います。
画質変更時は再生位置と一時停止状態を引き継ぎます。

Media Foundationにはセッション限定のIPv4ループバックURLを渡します。
中継は上流プレイリストから得た配信先を管理し、配信Cookie、元のURL、クエリ値を
Media Foundationの入力URLに含めません。配信URLが失効した場合は同じアカウントで
許可を1回更新します。コメントは別の公式配信先から取得し、再生時計で提示します。

ホスト型Windowsの検証は、通常画面の検索・選択操作を合成HTTP応答に接続し、映像と
音声が別トラックのHLSをMedia Foundationで確認します。実アカウント、実機の画面と
出力音声の検証は、この合成試験の範囲外です。実機確認時は既存のMyGoプロファイルを
流用せず、このブランチを別ディレクトリにビルドしてください。

[MyGoの視聴許可処理](https://github.com/sh4869221b/niconico-desktop-mygo/blob/fb31ef973b8b599e60b7141edc0955b2f924e3de/native_stream.go)
[MyGoのループバック中継](https://github.com/sh4869221b/niconico-desktop-mygo/blob/fb31ef973b8b599e60b7141edc0955b2f924e3de/native_hls.go)
