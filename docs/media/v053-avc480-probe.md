# 854×480 High CABAC の純V復号試験

`dev/v0.5.3` の `cf8dc59b0f12b98dad72c03cbc41a871c4bd705e` は厳格な360p veryfast全16画像の対応を取り込み済み。別枝には720p/1080pの診断と2スライスIDRの実験がある。今回は現行ブランチで854×480の新規合成ストリームが初期化時に拒否されることを確認した。

| 854×480、30 fps、High CABAC | 現行 | 明示オプション付き候補 |
| --- | ---: | ---: |
| x264 medium、I/P/B、CRF23 | 0/16（寸法） | 16/16、FFmpegの全表示面とDTS・PTS一致 |
| x264 veryfast、I/P/B、CRF23 | 0/16（寸法） | 4/16で次のB参照条件に達する |

`AvcDecoderOptions.allow_avc_480p` は、符号化面864×480と右端10輝度サンプルのクロップに限って許可する。マクロブロック数は54×30の1,620、保持できる短期参照は従来どおり最大4枚で、4:2:0の参照画素は合計2,488,320バイト。CABAC末尾規則、入力NALとスライス数の制限、既定の解像度は従来どおり。アプリではこの診断オプションを使わない。音声と実配信は対象外。

合成素材のSHA-256は `d4dbb440cef03c278089eb99832e2500dee0140f3303ff549b14537de12325f5`。FFmpeg 7.1.5の `testsrc2=s=854x480:r=30` から、[前段と同じ隔離x264ビルド](https://github.com/sh4869221b/niconico-desktop-v/blob/6dd4967113590f598e735e5992ee659e239e9dfb/docs/media/v053-avc360-b-three-stored.md)を生成時だけ読み込ませた。CABACの最終整列を符号器でゼロにし、生成後のNALは保った。

```sh
LD_LIBRARY_PATH=/path/to/fixture-x264 ffmpeg -nostdin -v error \
  -f lavfi -i testsrc2=s=854x480:r=30 -frames:v 16 -c:v libx264 \
  -crf 23 -preset medium -profile:v high -pix_fmt yuv420p -threads:v 1 \
  -video_track_timescale 30 -movflags empty_moov+default_base_moof+frag_every_frame \
  -use_editlist 0 native.mp4
python3 tests/standard_vod/avc480/oracle.py | diff -u tests/standard_vod/avc480/oracle.txt -
NICO_AVC_480P_TESTDATA="$PWD/tests/standard_vod/avc480" \
  python3 -B tools/toolchain/development.py v -- -stats -cc gcc test \
  -run-only '*native_480p_medium*' modules/media/avc_access_unit_test.v
```

オラクルはffprobeで独立に得た表示順とパケットのDTS・PTSを照合し、各PTSのFFmpeg復号Y/Cb/CrをSHA-256で比較する。Windows CIは同一のMP4とLinuxで照合するオラクルを使用する。
