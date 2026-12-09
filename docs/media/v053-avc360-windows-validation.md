# Windows x64 の x264 末尾互換検証

アプリの候補は `bcee47ca1ea5bdaf90606f3106c4f7581c6ca416`。検証ブランチの CI は `cmd`、`modules`、`tools/toolchain` をその候補と照合してから、公式 V 0.5.3 と既存の Windows D3D11・公式 UI の互換パッチでビルドする。通常の Windows の映像・PCM/NTFS 回帰と Linux・Windows の開発スモークは既存の手順を使う。

追加ジョブは x264 core 164 r3108 `31e19f9` の合成素材と、Windows CI の Gyan FFmpeg 9.1 で生成した素材を別々に検証する。初回の Gyan 実行では x264 core 165 r3223 `0480cb0` が使われた。生成元・参照の FFmpeg と、素材ごとのネイティブ MP4 の SHA-256 をログに記録する。r3108 の合成素材は同じ実行の成果物 `synthetic-avc-r3108` に含まれる。2本の I/P 素材は各16画像・25 fps。非対話の検査は PTS、表示順、RGBA、各30,720フレームの合成ステレオ PCM を参照と比較する。

Windows の GUI リンク時は、異なる起動モードで終了コード1が返っても標準エラーが空の場合がある。起動拒否の検査は終了コードと診断文が読めたかを別々に記録し、取得できた文言はローカル分離 HLS の引数案内と照合する。D3D11 の実画面は各 I/P 素材のフレーム番号を抜き取る。ソフトウェア時計が消費した PCM フレーム数を記録する。 [初回の Windows 実行](https://github.com/sh4869221b/niconico-desktop-v/actions/runs/48265778682)

再現用のジョブは `.github/workflows/v053-avc360-coverage-validation.yml` にある。公式 V 0.5.3 で `-d local_vod_ci -d local_vod_ui_probe` を指定した Windows D3D11 アプリと FFmpeg・NumPy を用意し、次を実行する。生成済み r3108 素材を使う場合は `--sources` を指定する。

```powershell
python -B tests/standard_vod/windows_x264_coverage.py verify $app $output --sources $r3108 --font $font
```
