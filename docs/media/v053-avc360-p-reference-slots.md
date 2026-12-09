# 360p CABAC Pの短期参照リスト

固定対照は `dev/v0.5.3` の `bcee47ca1ea5bdaf90606f3106c4f7581c6ca416`。H.264 §7.4.2.1 の `max_num_ref_frames` は保持する参照画像とスライディングウィンドウの上限を示します。§7.4.3 の `num_ref_idx_l0_active_minus1` は、スライスが使えるL0参照インデックスの上限を示します。§8.2.4.3.1 の短期リスト変更は、実在する短期参照を指定位置に挿入し、その位置より後の同じPicNumを除くため、既に確定した前方の枠と同じ参照を別の枠に置けます。 [ITU-T H.264 V16](https://www.itu.int/rec/T-REC-H.264-202606-I/en)

今回はフレーム符号化のCABAC Pが明示的に短期リストを変更する場合に限り、SPSの保持枚数を超える有効枠を既存の4枠まで扱います。既存のリスト解決で各枠をDPB上の実在する短期参照に対応づけます。参照位置が不明な場合やリストに空きが残る場合はエラーになります。PPSの既定枠の検査、DPBの上限、スライス末尾の規則、解像度とビン枠は従来どおりです。

## 元のx264パケットによる確認

FFmpeg 7.1.5・libx264 r3108の `testsrc2`、640×360・25 fps・CRF 23・medium・`bframes=0` の16画像を使用しました。元のMP4のSHA-256は `64993ae6b5780af6ef839ca47a14688b07cd71c2fb4e25f98239d8bd36b3ef7b` です。FFmpegの `trace_headers` はSPSの保持上限3枚、PPSの既定L0 3枠、第4画像の有効L0 4枠を示しました。第4画像の明示変更4コマンドが解決する `frame_num` は `[2, 2, 1, 0]` です。最初の2枠は同じ参照を使用し、2番目の枠の輝度オフセットは−1です。

独立したFFmpeg 7.1.5の診断ビルドで、CABACのインターMBの各8×8領域の先頭を観測しました。第4枠（インデックス3）は `frame_num=3..15` の全13画像に出現し、合計1,730観測点、第4画像では218観測点でした。この画像の第4枠だけが使う最古の参照の輝度面を差し替えると、純Vデコード結果も変わりました。 [FFmpegのCABACインターMB処理](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavcodec/h264_cabac.c)

固定対照はローカルの既存末尾互換を明示しても第4画像で停止しました。候補は同じ設定で16画像を最後まで再生し、RGBA・PTS・表示順がFFmpegと一致しました。純V試験では元のMP4からDTS・PTSを照合し、全16画像の符号化面640×368と表示面640×360の全YUV画素が一致しました。保持枚数は最大3枚でした。既定の厳格再生は、両版ともこの素材の先頭IDRの非ゼロCABAC整列を拒否します。 [ローカル末尾互換の条件](v053-avc360-coverage.md)

負例は第4画像の前で、5枠、変更なしの4枠、存在しない短期参照の指定、空きが残る変更リストを拒否しました。各拒否で参照と順序の状態を保持し、同じ正しいパケットを再提出して以降の全画素が一致しました。通常の厳格I/P・I/P/Bの既存ローカル素材、低遅延の単一参照I/P素材、2スライスと余分な末尾データの拒否も再実行しました。

Linuxのメディア試験は25ファイルが合格しました。アクセスユニットと複数参照の2ファイルは、最適化ビルドとUBSanでも合格しました。

## 再現

[公式V 0.5.3の隔離セットアップ](../development.md)を使用します。合成、ヘッダートレース、画素参照は検証時のFFmpeg・x264を使います。`$old` は固定対照から `-d local_vod_ci` を付けてビルドしたアプリです。

```sh
python3 -B tools/toolchain/development.py build --output "$out/app" -- -d local_vod_ci
python3 -B tests/standard_vod/x264_local_coverage.py "$out/app" "$out/coverage" --base "$old"
python3 -B tests/standard_vod/local_headless.py "$out/app" "$out/strict"
export NICO_AVC_CABAC_P_SLOTS_TESTDATA="$out/coverage/motion-no-b"
python3 -B tools/toolchain/development.py v -- -cc gcc test \
  modules/media/avc_access_unit_test.v modules/media/avc_cabac_multiref_test.v
ffmpeg -v info -i "$NICO_AVC_CABAC_P_SLOTS_TESTDATA/native.mp4" \
  -c:v copy -bsf:v trace_headers -f null -
```

独立した枠の観測では、FFmpegのCABACインターMBでL0の `ref_cache[0][scan8[4*q]]`（`q=0..3`）と対応する参照の `frame_num` を記録しました。MP4のアクセスユニットは `h264_mp4toannexb` でコンテナだけを変えて診断ビルドに渡しています。

検証範囲はLinuxの非対話アプリ経路です。Windowsの表示・音声出力と実配信は未検証です。
