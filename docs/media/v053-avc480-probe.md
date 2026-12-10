# 854×480 High CABAC の純V復号試験

`dev/v0.5.3` の `cf8dc59b0f12b98dad72c03cbc41a871c4bd705e` は厳格な360p veryfast全16画像の対応を取り込み済み。別枝には720p/1080pの診断と2スライスIDRの実験がある。今回は現行ブランチで854×480の新規合成ストリームが初期化時に拒否されることを確認した。

| 854×480、30 fps、High CABAC | 現行 | 明示オプション付き候補 |
| --- | ---: | ---: |
| x264 medium、I/P/B、CRF23 | 0/16（寸法） | 16/16、FFmpegの全表示面とDTS・PTS一致 |
| x264 veryfast、I/P/B、CRF23 | 0/16（寸法）、前段の480p候補では4/16 | 16/16、FFmpegの全表示面とDTS・PTS一致 |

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
  -run-only '*native_480p_*' modules/media/avc_access_unit_test.v
```

オラクルはffprobeで独立に得た表示順とパケットのDTS・PTSを照合し、各PTSのFFmpeg復号Y/Cb/CrをSHA-256で比較する。Windows CIは同一のMP4とLinuxで照合するオラクルを使用する。

## 3枚の短期参照を持つ参照B

`8800b3e9b9696734565f91a0936d206a12ed79cf` は同じveryfast素材の最初の4画像を画素一致で復号し、5枚目（DTS 4、PTS 6、POC 8）の参照Bで停止する。独立したFFmpeg 7.1.5の参照リスト計測では、復号前の短期DPBはPOC `12,4,0`、L0とL1は各1枠でPOC `4` と `12`。MMCO 1の `difference_of_pic_nums_minus1=2` はPOC 0を除去する。次の画像を復号する時点のDPBは `8,12,4` で、POC 6の非参照BはPOC 4と新たに保持されたPOC 8を参照する。

追加した条件は、空間ダイレクト、短期参照3枚（過去2、未来1）、L0/L1各1枠、既存のMMCO 1で非選択の古い過去参照1枚を除去する場合に限る。既存の処理で最後まで復号・検証した後にDPBへ反映する。参照リスト変更、長期参照、時間ダイレクト、別の除去対象は今回の追加範囲外。[ITU-T H.264 §8.2.4.2.3、§8.2.5.4.1](https://www.itu.int/rec/T-REC-H.264-202606-I/en)

veryfast素材は上記のコマンドで `-preset veryfast` を使う。SHA-256は `b99ecb8574c84f9eb279bc9ef9362e67d6f862789c506967a062e370248c0730`。符号器側の整列条件は同じ。オラクル生成は `python3 tests/standard_vod/avc480/oracle.py tests/standard_vod/avc480/veryfast.mp4`。
