# 分離fMP4 HLSの先頭編集とAACプライミング

固定対照は `d7d397b9a4f59291e196cb16198c03711c45c170`。FFmpeg 7.1.5で、既存の854×480・30 fps stock x264素材をコピーし、48 kHzステレオAACと分離fMP4 HLSに多重化した。マルチプレクサーの既定出力と `use_editlist=0` の対照を別々に生成し、出力した箱やパケットは編集していない。既定出力そのものについても `ffprobe -ignore_editlist 1` と既定の解釈を比較した。

| 対象 | 映画時間尺度1000の編集 | 無視時の先頭DTS / PTS | 適用時の先頭DTS / PTS |
|---|---|---:|---:|
| 映像、1/15360秒 | 空66ティックの後、媒体時刻1024から等速 | 0 / 1024 | −10 / 1014 |
| 音声、1/48000秒 | 空45ティックの後、媒体時刻0から等速 | 0 / 0 | 2160 / 2160 |

映像は約0.651 ms前に、音声は45 ms後に移る。音声の開始から映像の開始までの差は、66.667 msから21.016 msになった。このHLSでは、編集を有効にしてもしなくてもFFmpegが同じ52 AAC AUを復号し、PCMからプライミングを除去しない。別の通常MP4 AAC対照では、有限長の編集が媒体時刻1024から始まり、FFprobeが最初のAUに `skip_samples=1024` を付けた。復号PCMの先頭1,024ステレオフレーム（21.333 ms）が除去されたことを、編集無視時のPCMとの直接比較で確認した。 [Appleの編集リスト仕様](https://developer.apple.com/documentation/quicktime-file-format/edit_list_atom) · [FFmpeg 7.1.5のMOV時刻計算](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavformat/mov.c#L4566-L4610)

## 実験範囲

`new_split_vod_rendition_with_linear_edit` で明示した線形再生に限る。バージョン0に限定し、正の空編集1件に続く、FFmpegの断片化MP4で観測した長さ0・等速の媒体編集1件を扱う。空編集時間を最も近いトラック刻みに変換し、そこから媒体開始時刻を引いた一定のオフセットを、全セグメントのDTSとPTSに適用する。負のDTSは保持する。最初の提示サンプルの媒体時刻が編集開始と一致することを検査し、提示済みサンプルの廃棄を要する入力、AACの非ゼロ媒体開始、有限編集、異なる再生速度、追加編集、算術上限の超過を拒否する。既定の初期化と、編集付きレンディションのシークは引き続き拒否する。

映像2断片・音声3断片で、32画像の全画素と表示順、全映像・音声のDTS/PTS、フラグメントに宣言された短い最終AAC提示時間をFFmpegと照合した。AACのPNSを無効にした比較では52,240ステレオPCMフレームが最大1 LSB差。PNS実装には変更を加えていない。

## 再現

```sh
work=$(mktemp -d)
python3 -B tools/toolchain/development.py v -- -prod -cc gcc \
  -o "$work/probe" tests/standard_vod/probe
python3 -B tests/standard_vod/native_linear_edits.py "$work/probe"
python3 -B tests/standard_vod/native_aac_tail.py "$work/probe"
python3 -B tests/standard_vod/verify.py --stream "$work/probe"
python3 -B tests/standard_vod/verify_seek.py "$work/probe"
```
