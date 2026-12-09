# 360pの非参照Bペア

`dev/v0.5.3` の `f43795d1ac5be5f86e5ee396b4f9dd2423404537` を対照とした。FFmpeg 7.1.5 の libx264 で 640×360、25 fps、High、4:2:0 の合成映像を生成し、HLS に詰め替える際も各アクセスユニットのバイトを保持した。

16画像の8系列を比較した。ソースは `testsrc2`、`testsrc`、ぼかした `testsrc2`、プリセットは veryfast、fast、medium。最初の拒否は全系列で CABAC の非ゼロ整列ビットだった。既定は先頭から 0～2 画像、既存の `--x264-tail-compat` では 2～4 画像まで進んだ。調査したBの末尾では既存互換の対象となる6ビット幅以外にも末尾の1が現れた。末尾の受理条件は維持した。

短い別系列 `testsrc`、fast、CRF 23、`bframes=2:b-pyramid=none` では、その互換を明示すると第4復号画像の非参照Bで止まった。FFmpeg のヘッダートレース上の復号順は IDR(POC 0)、P(6)、B(2)、B(4)。2枚のBは同じ過去・未来参照を使い、どちらも `nal_ref_idc=0` で L0/L1 は各1枠。各Bより先に復号され、そのBの後に表示される画像はPの1枚なので、VUIの `max_num_reorder_frames=1` と両立する。[ITU-T H.264 Annex E](https://www.itu.int/rec/T-REC-H.264-202606-I/en)

## 受理範囲と照合結果

明示した `--flat-b-pair` で、既存のB条件を満たす I/P の短期参照2枚の間に、POC が増加する非参照Bを最大2枚受理する。追加で保持する復号状態は、最初のBの終了 POC のみ。2枚目の全スライスと末尾を検査し、POC 順を確認してから許可を消費する。新しい参照画像の確定で許可をリセットする。3枚目、参照Bの追加、既存のリスト・解像度・処理量の範囲拡張は対象外。

| 合成素材とオプション | 対照 | 候補 |
| --- | --- | --- |
| 4画像Bペア、既定 | 最初の CABAC 整列で停止 | 同じ位置で停止 |
| 4画像Bペア、末尾互換のみ | 3/4、2枚目のBを拒否 | 同じ位置で停止 |
| 4画像Bペア、末尾互換とBペア | 末尾互換のみで3/4 | 4/4、全画素・表示時刻一致 |
| 8画像、fast、Bが各区間に1枚、末尾互換 | 8/8、表示時刻・RGBA一致 | Bペアの有無の両方で8/8、表示時刻・RGBA一致 |
| 既存の厳格な25・30 fps素材 | 既存対照 | 64＋48画像の表示時刻・RGBA一致 |

4画像素材の独立した MP4 オラクルは DTS が `0,1,2,3`、復号順の PTS が `1,4,2,3`、表示順の PTS が `1,2,3,4`（1/25秒）。V試験は各画像のクロップ済み 640×360 と符号化面 640×368 のすべての Y/Cb/Cr サンプルを照合し、2枚の非参照BでDPBが変化しないことを確認する。アプリのローカルHLS試験は全画像の RGBA、調整済みの表示時刻、ステレオPCMを照合する。別の8画像Bペア系列は試作で3画像から5画像まで伸びた時点で既存の CABAC 整列拒否が残った。一般的なB付き素材の通し再生、GUI実時間表示、実機再生はこの検証の対象外。

## 再現

[公式 V 0.5.3 の隔離セットアップ](../development.md)と FFmpeg・ffprobe、Python 3、NumPy を使用する。FFmpeg は素材生成と照合時のみ使用する。

```sh
python3 -B tools/toolchain/development.py build --output /tmp/NiconicoDesktopV -- -d local_vod_ci
python3 -B tests/standard_vod/flat_b_pair.py --app /tmp/NiconicoDesktopV --output /tmp/nico-flat-b
NICO_AVC_CABAC_FLAT_B_PAIR_TESTDATA=/tmp/nico-flat-b/flat-pair \
  python3 -B tools/toolchain/development.py v -- -stats -cc gcc test \
  -run-only '*native_flat_b_pair*' modules/media/avc_access_unit_test.v
```

同じビルド条件で作った対照アプリは `flat_b_pair.py` の `--base` へ渡せる。実行した FFmpeg 版での `flat-pair/native.mp4` の SHA-256 は `e4f34f78fe3793e4ac2429cc0381f07895f5567b2a109e177596d219254eee4f`。
