# 360pの参照Bと先に表示される従属B

対象は `6dd4967113590f598e735e5992ee659e239e9dfb` と同じ、640×360、25 fps、High CABACの合成veryfast素材16画像。MP4のSHA-256は `7f4a6a8d38611aa9af419ea38b441a7736c6a6074085ed4adbe771068cc38692`。

| 16画像素材、既定の厳格モード | 対照 | 候補 |
| --- | ---: | ---: |
| 純Vで復号し、画素・DTS・PTSが一致した画像 | 6/16 | 16/16 |
| ローカルHLSでRGBA・表示順・表示時刻が一致した画像 | 5/16 | 16/16 |

## 参照と表示順

対照が止まるDTS 6、PTS 8の画像はPOC 12の短期参照B。復号前のDPBはPOC 16、8、4、0。既定の有効リストはL0がPOC 8、L1がPOC 16で各1枠。既存のMMCO 1処理がPOC 0と4を除去し、現在のBはスライス検証後に登録される。候補が追加するのは、DPBに4枚、過去参照3枚・未来参照1枚、空間ダイレクト、L0/L1各1枠、MMCO 1で古い非選択参照2枚を古い順に除去する組み合わせ。

次に復号されるDTS 7、PTS 7の非参照B（POC 10）が先に表示される。DPBに残るPOC 12、16、8のうち、L0の有効1枠がPOC 8、L1の有効1枠がPOC 12。空間ダイレクトのコロケート画像はL1[0]なので、保持中のPOC 16はこのBの有効L1には入らない。FFmpeg 7.1.5の参照リストと空間ダイレクトの計測では、POC 10の776呼び出しすべてがPOC 12を選択した。Vも既存のL1[0]のメタデータを使う。従属Bの従来条件であるDPB3枚、過去1枚、未来2枚、空間ダイレクト、並べ替え深度2以上は維持し、この条件内でL1が1枠の場合を受理する。既存のL1上限は2枠のまま。[ITU-T H.264 §8.2.4.2.3、§8.4.1.2.1–2](https://www.itu.int/rec/T-REC-H.264-202606-I/en) · [FFmpegのコロケート画像参照](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavcodec/h264_direct.c#L346-L351)

フル素材の復号順のPTSは `2,4,3,6,5,10,8,7,9,14,12,11,13,17,15,16`、表示順は `2` から `17`。いずれも元MP4の1/25秒単位。HLSへの詰め替えはアクセスユニットを保持し、音声に合わせた時刻移動だけを加える。復号した全画像で符号化面640×368と表示面640×360の全Y/Cb/Crが一致した。既存の25/30 fps素材でも計112画像が一致し、30 fps素材にはL1を2枠使うBが6枚含まれる。試験はLinuxの非対話再生経路を対象とし、実配信や一般のB構成の対応を示すものではない。

## 再現

[前段の合成素材とエンコーダー準備](https://github.com/sh4869221b/niconico-desktop-v/blob/6dd4967113590f598e735e5992ee659e239e9dfb/docs/media/v053-avc360-b-three-stored.md)と同じ隔離x264、公式V 0.5.3、FFmpeg/ffprobe 7.1.5を使う。生成後の映像NAL、CABACの受理規則、資源上限、再生タイミングは保持する。

```sh
python3 -B tools/toolchain/development.py build --output /tmp/NiconicoDesktopV -- -d local_vod_ci
python3 -B tests/standard_vod/b_three_stored.py --app /tmp/NiconicoDesktopV \
  --x264-lib /path/to/fixture-x264 --output /tmp/nico-dependent-b
NICO_AVC_CABAC_B_THREE_STORED_TESTDATA=/tmp/nico-dependent-b \
  python3 -B tools/toolchain/development.py v -- -stats -cc gcc test \
  -run-only '*native_b_with_three_stored_pictures*' modules/media/avc_access_unit_test.v
```

同じ条件でビルドした対照アプリ（`6dd4967`）は `--base` で指定する。対照の16画像素材は再生ワーカーで5画像の提示後に停止し、候補は16画像と30,720ステレオPCMフレームを出力する。PCMの最大差は1 LSB。
