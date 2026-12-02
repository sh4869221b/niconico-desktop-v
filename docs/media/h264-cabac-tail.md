# 固定QP 18のCABAC末尾

FFmpegの合成 `testsrc2` 640×360・30 fpsを、libx264 r3108（`31e19f9`）でHigh、`veryfast`、固定QP 18、単一参照、Bなし、重み付きPなし、デブロッキング有効で符号化しました。第3画像の拒否位置は、CABAC停止ビットより後の最終バイトの最下位ビットです。

## 第3画像の位置照合

FFmpeg 7.1.5の `trace_headers` はエミュレーション防止バイトを除いた位置を表示し、1バイトのNALヘッダーを含めて数えます。下記はVCL NAL先頭を0とした位置です。

| 位置 | 値 |
| --- | --- |
| SPS／PPS | `log2_max_frame_num_minus4=0`、POC type 2、参照画像1、既定のlist 0は1件、CABAC有効、`pic_init_qp_minus26=-8` |
| 8–18 | `first_mb_in_slice=0`、`slice_type=5`、PPS 0、`frame_num=2` |
| 19–21 | 参照数上書き0、参照リスト変更0、適応参照マーキング0 |
| 22–26 | `cabac_init_idc=0`、`slice_qp_delta=0`、デブロックidc 0と両オフセット0 |
| 27–31 | CABAC開始前の整列ビット `11111` |
| 32 | CABAC算術データ開始。純VのNALヘッダーを含めないRBSPでは位置24。9ビットの初期 offset は230、range は510。 |

Astra はITUの表を使う独立算術リーダーと純Vの一時トレースを照合しました。第2・第3画像の各920マクロブロックについて終端判定時のカーソル、range、offset、ビン数が一致しました。第3画像ではさらに全76,268ビン（regular 63,019、bypass 12,312、terminate 937）の種類・コンテキスト、復号値、消費カーソル、range、offsetが一致しました。両ビン列のCSVの SHA-256 は `8b10fa216d55ebc59515eb386b9b2bd6055f73de9c6c451bd6944d00b664fbd5` でした。

最後の終了ビンは range 305、offset 303から1になり、range は303、offset は303です。この判定で入力ビットを追加で読みません。最後に取り込まれた1はRBSP位置59578で、H.264ではこれが `rbsp_stop_one_bit` です。その後に残る5ビットは `00001` です。元NALはヘッダー込み7,450バイト、ヘッダーと1個のエミュレーション防止バイトを除いたRBSPは7,448バイトです。違反する1はRBSP位置59583、元NALのバイト7449の最下位ビットにあります。 [ITU-T H.264 V15 §§7.3.2.10、9.3.3.2.4](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

## エンコーダ側の対照

同じ生の3画像をx264のフレーム番号0〜2と7〜9で符号化しました。後者は先頭に最初の生画像を7回加え、番号7にIDRを要求し、そのIDRから最後までのGOPを抽出します。SPS/PPSは共通です。IDRの `idr_pic_id` は0から1に変わり、第2画像のVCL NALは全バイト一致します。第3画像のVCL NALの最初かつ唯一の差はバイト7449の `e1` から `e0` への変化です。x264のflush処理はフレーム番号で既定のビットマスクを参照し、番号2では1、番号9では0を出力します。 [x264 r3108 のflush実装](https://raw.githubusercontent.com/mirror/x264/31e19f9/common/cabac.c#L154-L165)

FFmpegでは両方の3画像について表示1,036,800サンプルと符号化1,059,840サンプルが一致しました。FFmpegのCABACスライス処理は終端判定からスライスを完了させ、純Vのような停止後のビット単位のゼロ検査を行いません。純Vは元のGOPの先頭2画像と、番号7から抽出したGOP全3画像で同じ表示画素と符号化参照を返します。元の第3画像は非ゼロ整列で拒否し、直前の参照を保持します。 [FFmpeg 7.1.5 のスライス実装](https://raw.githubusercontent.com/FFmpeg/FFmpeg/n7.1.5/libavcodec/h264_slice.c#L2413-L2488)

別の破損試験は `e0` の最下位ビット以外の整列ビットを立てる、停止ビットを消す、非ゼロの末尾ワードを付加する、の3ケースを検査します。すべて拒否した後に、同じネイティブの `e0` パケットを再試行して画素と参照を照合します。

## 再現と範囲

```sh
cabac_dir="$(mktemp -d)"
python3 -B modules/media/testdata/avc_cabac_p_intra/generate.py "$cabac_dir"
ffmpeg -nostdin -loglevel info -i "$cabac_dir/fixed_qp18.mp4" \
  -c:v copy -bsf:v trace_headers -f null -
NICO_AVC_CABAC_P_INTRA_TESTDATA="$cabac_dir" \
  v -prod -cc gcc test modules/media/avc_cabac_p_intra_test.v
```

現行のHigh CABAC経路で扱うのはPOC type 0または2、短期参照は最大4枚、単一スライスのI/Pです。B、5枚以上の参照、P内の制約付きイントラとI_PCMは対象外です。 [単一参照Pの重み付き予測](h264-cabac-weighted-p.md)・[4枚参照の照合](h264-cabac-fourref.md)

明示したx264末尾互換モードでも、停止位置とパディングを検証して `fixed_qp18` の3画像を照合しました。 [アクセスユニットと末尾互換の範囲](h264-access-unit.md)
