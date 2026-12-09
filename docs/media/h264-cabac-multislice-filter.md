# 360pの上下2スライスIDRでの帯内デブロッキング

固定対照は `b7474133a13d1d3e814dd972a674636d95f544d4` です。既存の `allow_cabac_360p_two_slice_idr` で、640×360表示（符号化640×368）、プログレッシブHigh CABACの短期参照IDRを対象にしました。幅全体を使う上下2帯の両ヘッダーが `disable_deblocking_filter_idc=2` のとき、既存フィルターを帯ごとに適用します。

帯の再構成後に、各帯のマクロブロックQP、変換サイズとスライスのオフセットを使って、ラスタ順・垂直辺から水平辺の順でフィルターを通します。下帯の先頭行に上側の帯の画素を渡さないため、共有境界を越える辺は処理されません。両帯の厳格なCABAC終端を検証し、符号化面を連結してから参照を更新し表示用にクロップします。従来の1/1（両帯ともフィルター無効）を含め、明示オプションでの許可は1/1と2/2に限ります。0と混在を拒否します。省略された値は0です。Astraがこの範囲、既存フィルターと共有境界の扱いを独立レビューしました。 [ITU-T H.264 V16 §§7.4.3、8.7、8.7.2.4](https://www.itu.int/rec/T-REC-H.264-202606-I/en)

## 未編集x264出力での照合

FFmpeg 7.1.5とx264 r3108で、合成 `testsrc2` の左端に小さな輝度段差を設け、8画像をIDRに強制しました。 `threads=2:sliced-threads=1` の版は全16スライスが `idc=2`、同じ元映像を `threads=1:sliced-threads=0` でエンコードした比較版は全16スライスが `idc=0` です。FFmpegのヘッダートレースで確認した各画像の開始マクロブロックは0と480（輝度行192、色差行96）でした。両MP4のNALはエンコーダー出力のままです。 [x264のヘッダー生成](https://github.com/mirror/x264/blob/31e19f9/encoder/encoder.c#L201-L209)

`-skip_loop_filter all` で両MP4を復号すると、全8画像の符号化面がバイト一致しました。同じ未フィルター画素から始まるため、次の位置で出た差を共有境界を渡るフィルターの対照に使えます。FFmpegのQP表示でも、境界に接する両側のマクロブロックはQP 28でした。

| `idc=2` で厳格復号を通ったPTS | フィルターで値が変わったY 上帯／下帯 | Cb 上帯／下帯 | Cr 上帯／下帯 | `x=0` の共有境界直上・直下のY（未フィルター → `idc=2` → `idc=0`） |
| ---: | ---: | ---: | ---: | --- |
| 512 | 10,825／5,200 | 3,150／1,436 | 2,645／1,368 | 99・104 → 99・104 → 101・102 |
| 1536 | 10,419／5,623 | 3,047／1,615 | 2,804／1,474 | 99・104 → 99・104 → 101・102 |

既定では `idc=2` の2スライス8画像すべてを拒否しました。プローブで厳格復号を通った2画像は、上表の境界を含む640×368の符号化面と640×360の表示面のY・Cb・CrがFFmpegと完全一致しました。残る6画像はCABAC整列エラーでした。以前のx264整列互換オプションを同時に指定した場合も、この2スライス経路の終端は厳格です。`idc=0` の比較版はプローブでも全8画像を拒否しました。DTS・PTS・表示順はFFprobeと一致し、タイムスケールは15,360です。

再生成した既存の5つのMP4は、固定対照の素材とバイト一致しました。回帰試験には1スライス復号、`idc=1` の2スライスIDR、直後の1スライスPによる参照連鎖も含まれます。フィルター付き2スライスIDRを参照するネイティブの後続P、複数スライスP/B、Windows実機は未検証です。

## 再現

```sh
fixtures="$(mktemp -d)"
python3 -B modules/media/testdata/avc_cabac_multislice/generate.py "$fixtures"
sha256sum "$fixtures"/two_idr_filter_*.mp4
for variant in band cross; do
  ffmpeg -xerror -i "$fixtures/two_idr_filter_$variant.mp4" -map 0:v:0 \
    -c:v copy -bsf:v trace_headers -f null -
done
NICO_AVC_CABAC_MULTISLICE_TESTDATA="$fixtures" \
  v -prod -cc gcc test -run-only '*two_slice*' modules/media/avc_access_unit_test.v
```

`two_idr_filter_band.mp4` のSHA-256は `2774bc0e3dcc6f6b99d7dc63922fdf782efcc4c187bf082ca03caaf6dabcaac8`、`two_idr_filter_cross.mp4` は `61b9a248d35c47b65a770e9693874f0400a1b23c6e66b1f031378a5f5a694736` です。FFmpegとx264は合成素材および比較用のオラクルに使用しています。

V 0.5.2 `7647ce1` のLinux既定・最適化・UBSanで各19試験ファイルが合格しました。Windows x64はアクセスユニット試験のクロスリンクまで確認しました。Vが生成したWindows標準ライブラリの宣言には警告が出ました。
