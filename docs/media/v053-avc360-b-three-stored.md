# 360pの非参照Bと3枚の短期参照

対象は `dev/v0.5.3` の `f43795d1ac5be5f86e5ee396b4f9dd2423404537`。短期参照3枚のうち、表示順で過去2枚、未来1枚を持つ非参照CABAC Bが、既定のL0とL1を各1枠だけ使う構成を受理する。

既定のB参照リストはL0の先頭を最も近い過去の短期参照、L1の先頭を最も近い未来の短期参照とする。この構成では先頭が異なり、各1枠の予測に使う画像は変わらない。復号済み画像バッファには従来の3枚が残り、非参照Bの復号後も画素と参照メタデータは同じ。Bのヘッダー解釈、参照リスト変更・有効枠の上限、画面サイズ、CABAC末尾と処理量の検査は従来の条件を使う。[ITU-T H.264 §8.2.4.2.3](https://www.itu.int/rec/T-REC-H.264-202606-I/en)

## 合成素材の比較

| 640×360、25 fps、High、veryfast、CRF23 | 対照 | 候補 |
| --- | ---: | --- |
| 元の16画像素材 | 4/16 | 6/16。次の参照Bで停止 |
| 同じ設定で独立に生成した6画像素材 | 4/6 | 6/6。ローカルHLSで完走 |

両素材とも、復号順の5画像目（DTS 4、PTS 5、1/25秒単位）はPOC6の非参照B。純Vの保持順はPOC8、4、0。FFmpeg 7.1.5の参照リスト構築直後の計測は、IDRをPOC0とした場合にDPB3枚、L0の有効1枠がPOC4、L1の有効1枠がPOC8と示した。V試験はこれらの参照画像を確認し、そのBの前後でDPBが一致することを確認する。元の16画像素材の次の拒否はDTS 6、PTS 8、POC12の参照B。L0/L1各1枠でDPBに4枚を持つため、今回の受理範囲外となる。

候補は各素材で復号した6画像について、FFmpeg参照の符号化面640×368と表示面640×360の全Y/Cb/Cr、DTS、PTSに一致した。6画像素材はPTSが復号順で `2,4,3,6,5,7`、表示順で `2,3,4,5,6,7`。アプリの再生ワーカーではローカルHLSの全6画像のRGBAと表示順、12,288ステレオPCMフレームを照合した。既存の厳格な25 fpsと30 fpsの計112画像も同じワーカーで一致した。PCMの最大差は1 LSB。試験対象は合成素材とLinuxの非対話再生経路。

## 再現

[隔離した公式 V 0.5.3](../development.md)、FFmpeg/ffprobe 7.1.5、Python 3、NumPyを使用する。動画生成専用のx264は `31e19f92f00c7003fa115047ce50978bc98c3a0d`。隔離した作業コピーのCファイルで、CABACフラッシュ時にフレーム番号由来の最下位ビットを追加する式だけを省き、`./configure --enable-shared --disable-cli --disable-asm --bit-depth=8 --chroma-format=420` と `make` を実行する。生成後のNALは変更せず、生成時だけそのライブラリーを使用する。[x264の該当箇所](https://github.com/mirror/x264/blob/31e19f92f00c7003fa115047ce50978bc98c3a0d/common/cabac.c#L165-L182)

```sh
python3 -B tools/toolchain/development.py build --output /tmp/NiconicoDesktopV -- -d local_vod_ci
python3 -B tests/standard_vod/b_three_stored.py --app /tmp/NiconicoDesktopV \
  --x264-lib /path/to/fixture-x264 --output /tmp/nico-three-stored
NICO_AVC_CABAC_B_THREE_STORED_TESTDATA=/tmp/nico-three-stored \
  python3 -B tools/toolchain/development.py v -- -stats -cc gcc test \
  -run-only '*native_b_with_three_stored_pictures*' modules/media/avc_access_unit_test.v
```

対照側も同じビルド条件で作成して `--base` に指定できる。再現時のMP4 SHA-256は以下のとおり。

- 6画像 `86dec6970c7babcf8bcd5308eb3272369c025062f0ef02d5e83cdb1395c34237`
- 16画像 `7f4a6a8d38611aa9af419ea38b441a7736c6a6074085ed4adbe771068cc38692`
