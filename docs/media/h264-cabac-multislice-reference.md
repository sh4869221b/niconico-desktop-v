# 360pの2スライスIDRを後続の1スライスPが参照する試験

固定対照は `a611e382d72da8aa85c54aee1a6f9aa69fc8e49c` です。既存の `allow_cabac_360p_two_slice_idr` だけを指定し、640×360表示のHigh CABAC、8ビット4:2:0、デブロッキング無効、厳格CABAC終端で検証しました。実行時の復号ソースに変更はありません。 [2スライスIDRの受理条件](h264-cabac-multislice-idr.md)

## ネイティブエンコードと独立照合

FFmpeg 7.1.5とx264 r3108で、同じ `testsrc2=s=640x360:r=30` の最初の4画像を一度だけエンコードしました。基準は `slices=1`、入力番号1だけ `zones=1,1,slices=2` とし、最初の2画像をIDRに強制しました。x264は対象画像のゾーンに入るとスライス数を変更し、次の画像で基準値に戻します。生成MP4のNALとパケットには手を加えていません。 [x264の再設定](https://github.com/mirror/x264/blob/31e19f9/encoder/encoder.c#L1905-L1909) · [x264のゾーン適用](https://github.com/mirror/x264/blob/31e19f9/encoder/ratecontrol.c#L1419-L1428)

一つのSPS/PPSを持つトラックで、FFmpegの `trace_headers` が CABAC、POC type 2、最大参照数1、Pの有効L0参照数1、L0の並べ替えと適応的参照マーキングの無効、全スライスの `disable_deblocking_filter_idc=1` を示しました。次の4画像を厳格モードの終端と通常のビン枠で復号し、FFmpegの640×368符号化面と640×360表示面のY、Cb、Crが全サンプル一致しました。FFprobeのDTS・PTS・表示順も一致しました。タイムスケールは15,360です。 [ITU-T H.264 V16 §§7.4.2.10、8.2.4、8.2.5](https://www.itu.int/rec/T-REC-H.264-202606-I/en)

| DTS＝PTS | 種別 | `first_mb_in_slice` | コミット後の `frame_num` | 次の `frame_num` |
| ---: | --- | --- | ---: | ---: |
| 0 | 旧IDR | 0 | 0 | 1 |
| 512 | 新IDR | 0、480 | 0 | 1 |
| 1024 | P | 0 | 1 | 2 |
| 1536 | P | 0 | 2 | 3 |

## 参照が切り替わる証拠

旧IDRの次に、新IDRの1本目だけを与える試験では画像終端で拒否され、旧DPBが維持されました。続けて元の2スライスIDRを与えると、両帯の終端を通過し、結合済みの符号化画像が唯一の参照としてコミットされました。後続Pで参照位置が1、2と進むことも確認しました。

旧IDRの番号は新IDRと同じ0です。Vの対照試験では新IDRのアクセスユニットを省き、旧IDRに対してPTS 1024の**同じ未編集Pパケット**を渡しました。復号自体は成功しましたが、FFmpegの正しい系列と比べ、表示輝度で上帯14,683画素、下帯6,910画素、色差込みで39,132サンプルの差が出ました。Astraは元のVCLを用いたFFmpegの別対照でも、上下両帯の差分数を再現しました。公開する生成器はx264から出た元の4画像の系列だけを用います。

## 再現

```sh
fixtures="$(mktemp -d)"
python3 -B modules/media/testdata/avc_cabac_multislice/generate.py "$fixtures"
sha256sum "$fixtures/reference_chain.mp4"
ffmpeg -xerror -i "$fixtures/reference_chain.mp4" -map 0:v:0 -c:v copy \
  -bsf:v trace_headers -f null -
NICO_AVC_CABAC_MULTISLICE_TESTDATA="$fixtures" \
  v -prod -cc gcc test -run-only '*then_single_slice_p_uses_committed_reference*' \
  modules/media/avc_access_unit_test.v
```

`reference_chain.mp4` のSHA-256は `b2427c0f40197550e76eae3e47784593c1db25eb5b45f8c1147e2af18ddc38a2`、PTS 1024のPのAVCCパケットは `485f33d42aedbde1a8e9344a7956d11da15471b53d04af178dc08861ad49df66` です。

V 0.5.2 `7647ce1` のLinux既定・最適化・UBSanで各19試験ファイルが合格しました。Windows x64はアクセスユニット試験のクロスリンクまで確認しました。今回の参照照合はフィルター無効・1参照のこの系列を対象とし、複数スライスP/B、フィルター有効の2スライスIDRを参照するネイティブの後続P、Windows実機は未検証です。
