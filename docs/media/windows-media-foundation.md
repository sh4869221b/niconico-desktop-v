# Windows の Media Foundation ローカル再生

主画面の「ローカル動画」または `--local-video [絶対MP4パス]` から、既定の Media Foundation プレイヤーを開きます。Windows x64 のローカル NTFS 上にある上限64 MiBの通常MP4を扱います。選んだファイルは既存の安全なハンドル経路で読み、Media Engine にメモリ内のバイトストリームを渡します。

`--local-video --backend=pure-v` は既存の純Vローカル分離HLSを開きます。従来の `--local-split-vod`、ループバックおよび合成フィクスチャの導線は引き続き利用できます。対応外のOSでMedia Foundationを明示した場合や、OS側で Media Foundation が使えない場合は失敗理由を表示します。バックエンド間の自動切替はありません。

Media Engine が音声と映像を同期させ、コメント時計は同じ `GetCurrentTime` を読みます。停止は Media Engine を閉じ、再生し直すと選択したファイルの先頭から開きます。初期実装の映像は D3D11 テクスチャから640×360のプレビューに転送し、V UIへ表示用に渡します。WARPを使用した場合は検証ログに記録します。

MyGoの公開実装からは、Media Engineの再生時計を映像・コメントで共有し、初期化エラーを明示する設計を参考にしました。Vの公開詳細画面には、利用条件を確認した認証済みメディア入力がまだありません。この実装の対象はローカルMP4です。

- [Media Engine の時計](https://learn.microsoft.com/en-us/windows/win32/api/mfmediaengine/nf-mfmediaengine-imfmediaengine-getcurrenttime)
- [映像フレームの取得判定](https://learn.microsoft.com/en-us/windows/win32/api/mfmediaengine/nf-mfmediaengine-imfmediaengine-onvideostreamtick)
- [MyGo の Media Foundation 実装](https://github.com/sh4869221b/niconico-desktop-mygo/blob/fb31ef973b8b599e60b7141edc0955b2f924e3de/dependencies/mygo/ui/video/mf_windows.go)
