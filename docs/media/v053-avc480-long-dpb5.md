# 480pの長いGOP系列と5枚の短期参照

比較元は `696dbb9bdcdb75c269d3096546665c3a3149bff6`。FFmpeg 7.1.5の `testsrc2` を公開版x264 r3108で854×480、30 fps、High Level 3.1、CRF23、単一スレッドで符号化した。各系列は7秒、210画像。復号順のIDR位置は0・60・120・180で、入力パケットは多重化後も編集していない。

| 系列 | SPSの参照上限 | 比較元の明示互換 | この枝の明示互換 |
|---|---:|---|---|
| veryfast、既定B | 4 | 210/210 | 210/210 |
| fast、既定B | 4 | 210/210 | 210/210 |
| medium、既定B | 4 | 210/210 | 210/210 |
| slow、既定B | 5 | 0/210、SPSの参照上限 | 0/210、対象外 |
| slow、`bframes=0:weightp=0` | 5 | 0/210、SPSの参照上限 | 210/210、5参照フラグも明示 |

通った全画像について、FFmpegの表示順で得たY/Cb/Crの全画素と、ffprobeのDTS・PTSを照合した。公開版素材の初回IDRは厳格なCABAC終端で拒否される。slowの既定Bはそれより前に参照予算で拒否される。

## 5枚目の参照とその置換

対象は既存の480p設定に加えて `allow_avc_480p_five_references` を明示した場合の、符号化面864×480、表示面854×480、High CABAC Level 3.1、POC type 2、VUIで並べ替え0、重み付きP無効のI/P。54×30の1,620 MBに対して5枚で8,100 MBを保持する。Level 3.1 Annex AのMaxDpbMbsは18,000。保持画素は5枚で3,110,400バイト、従来の4枚は2,488,320バイト。この数は保持画素のみで、処理中の画像やCABAC作業領域を含まない。 [ITU-T H.264 Annex A、§8.2.4、§8.2.5](https://www.itu.int/rec/T-REC-H.264-202606-I/en)

独立したFFmpeg 7.1.5で、リスト構築直後とCABACの参照インデックス復号直後を記録した。DTS 5、POC 10のPでは復号前のframe_numが新しい順に `4,3,2,1,0`、L0のPOCが `8,6,4,2,0`。MB座標(34,0)などでL0 index 4がPOC 0を参照した。純Vでもこの画像の直前に5枚を確認し、隔離コピーの5枚目の画素だけを差し替えると出力が変わる。復号・検証後に最古のframe_num 0を除去し、`5,4,3,2,1` へ更新する。テストは残存画像の同一性、16で折り返すframe_num、各IDRでのDPBの再初期化を以後のGOPでも確認する。 [FFmpegの参照リスト構築](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavcodec/h264_refs.c) · [FFmpegのCABAC参照インデックス](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavcodec/h264_cabac.c#L1477-L1502)

slowの既定Bを調べるため容量だけを変更したローカル診断では、最初の2枚はFFmpegと一致し、DTS 2、PTS 3、MB 1の時間ダイレクトBで停止した。`direct=spatial` を指定する別系列では、DTS 5で従来の従属Bの参照条件に達した。また、`bframes=0` のみで重み付きPを残した別系列は、DTS 5でL0の6枠を要求した。保持画像5枚と、同じ画像を含み得る有効リスト6枠は別の制約である。これらの診断変更は候補に含めていない。

## 再現

```sh
fixture_dir=$(mktemp -d)
sh tests/standard_vod/avc480/generate_long.sh "$fixture_dir"
NICO_AVC_480P_LONG_TESTDATA="$fixture_dir" \
NICO_AVC_480P_TESTDATA="$PWD/tests/standard_vod/avc480" \
  python3 -B tools/toolchain/development.py v -- -prod -stats -cc gcc test \
  -run-only '*native_480p_*' modules/media/avc_access_unit_test.v
```

`slow-ip5.mp4` のSHA-256は `7dcf7594335cb61132f32553d261a596fe412deb9d157a93b8a304175b038681`、slow既定の対照は `d33f3d5745e85e1236f1e435e463f5842a7d3837aa6ab4c21924ec6f8c68f4ed`。
