# 編集付き分離fMP4 HLSの720p・1080p試験

基準はWindowsで編集付きシークを通した `8542e77c84050bce61899cf5ed84ae46320896f5`。以前の単体試験の `low.mp4`（スクロールするカラーバー、High CABAC、x264 medium、CRF 23、30 fps、単一スライス）を再符号化せず、FFmpeg 7.1.5で2 GOPの分離fMP4 HLSへ格納した。2回繰り返した映像の全パケットのSHA-256は、元ファイルのパケット列2回分と一致した。音声は合成AAC-LC、48 kHzステレオ、PNS無効、入力を1024サンプル単位にパディングした。編集リストはFFmpegの出力を使い、生成後のメディアは編集していない。 [以前の単体試験・生成器](https://github.com/sh4869221b/niconico-desktop-v/tree/7e6e18e7afef487af3c94263740d51c3e268a523/modules/media/testdata)

検証APIに限って、720pは `allow_cabac_720p`（Level 3.1、80×45 MB、クロップなし）、1080pは `allow_cabac_1080p_probe`（Level 4.0、120×68 MB、下端8画素をクロップ）を使う。どちらも既存の線形編集と `allow_x264_cabac_padding_bit` を明示した。短いAAC末尾、追加のCABACビン予算、5参照は有効にしていない。4参照の符号化面は最大5,529,600／12,533,760バイト。従来の4 MiB AU、256 KiB断片、12提示画像の枠を維持する。診断オプションは通常のアプリで自動選択しない。

| 合成対照 | 最初の停止箇所 |
| --- | --- |
| `-hls_time 0.45` | プレイリスト。AACレーンにFFmpegが `TARGETDURATION:0` を出力した |
| `-hls_time 0.60`、HD指定なし | MP4初期化読込後のAVCデコーダー生成。従来の寸法検査 |
| `0.60`、HD指定あり、CABAC厳格 | 映像復号。先頭IDRの非ゼロ整列 |
| `0.60`、HDと末尾互換を明示、`low` | 両レーン完走。音声・シークで追加の停止なし |
| `0.60`、HDと末尾互換を明示、動く `testsrc2` の `medium` | 映像断片の読込。最初の断片が720pで302,884 B、1080pで510,644 Bとなり、256 KiBを超える |

| 素材 | 通し再生 | 第2映像IDRでシーク | 独立した第2音声断片境界でシーク |
| --- | --- | --- | --- |
| 720p | 映像48枚、音声97,280 PCMフレーム | `13302/15360`、映像24枚・PCM57,871フレーム | `31856/48000`、映像30枚・PCM67,584フレーム |
| 1080p | 映像40枚、音声97,280 PCMフレーム | `11254/15360`、映像20枚・PCM64,271フレーム | `31856/48000`、映像22枚・PCM67,584フレーム |

通しとシークの全表示画素、DTS・PTS、表示順をFFmpegの記録と照合した。PCMはシーク時に通し純Vと完全一致し、通し・シークともFFmpegとの差は最大1 LSB。2種類の境界で、旧世代の映像・音声応答をそれぞれ拒否した。表示前キューの試験は純Vのプローブ内に限定した。断片枠を超える素材の再生と、一般的なHD配信の対応は今回の範囲外。

## 再現

```sh
work=$(mktemp -d)
git worktree add --detach "$work/generators" 7e6e18e7afef487af3c94263740d51c3e268a523
for height in 720 1080; do
  python3 -B "$work/generators/modules/media/testdata/avc_cabac_${height}p/generate.py" \
    "$work/${height}p"
done
python3 -B tools/toolchain/development.py v -- -prod -cc gcc \
  -o "$work/probe" tests/standard_vod/probe
python3 -B tests/standard_vod/native_hd_hls.py "$work/probe" \
  --inputs-720p "$work/720p" --inputs-1080p "$work/1080p"
```
