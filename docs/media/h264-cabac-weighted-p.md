# High CABAC P の重み付き単方向予測

プログレッシブ8ビット4:2:0、POC type 0または2、list 0の単一短期参照、単一スライスを使うHigh CABAC Pに、明示的重み付き予測を追加しました。PPSの `weighted_pred_flag` が1の場合、Pスライスの参照リスト変更フラグと参照マーキングフラグの間で `pred_weight_table` を読みます。PPSの `weighted_bipred_idc` の有効値0〜2の作用はBスライスに限られます。予約値3とBaselineの非ゼロ重み付き予測フラグは拒否します。 [ITU-T H.264 V15 §§7.3.2.2、7.3.3、7.3.3.2、7.4.2.2、A.2.1](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

輝度と色差の分母指数は別々に0〜7、明示重みとオフセットは−128〜127です。フラグを省略した成分は重み `1 << denom` とオフセット0を使います。この重みは分母指数7なら128です。色差フラグが1の場合はCbとCrの組を順に読みます。各成分の補間結果 `p` に `((p * weight + round) >> denom) + offset` を適用し、0〜255にクリップします。右シフトは算術シフトです。`round` は指数0で0、それ以外では `1 << (denom - 1)` です。 [ITU-T H.264 V15 §§7.4.3.2、8.4.2.3.2 式(8-274)、8.4.3](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

整数・分数画素の動き補償後、残差加算前に `P_Skip` を含む全インター分割へ適用します。P内イントラは通常のイントラ予測を使います。復元とデブロッキングを通った符号化領域全体を後続画像の参照にします。Astraは構文の位置、負数の丸め、クリップ順序とスキップ条件を独立に照合しました。

## ネイティブx264とFFmpegの照合

FFmpeg 7.1.5とlibx264 r3108（`31e19f9`）で合成 `testsrc2` の最初の画像を640×360・30 fps、High、`veryfast`、QP 18で符号化します。主な設定は `ref=1:bframes=0:weightp=1:cabac-idc=0:deblock=0,0` です。FFmpegで復元したIDRにフェードまたはゲインを適用し、P1の入力を作ります。最後に復元したP1を入力へ追加し、P2だけQP 31のゾーンで符号化します。P2は重み指定なしの全920スキップです。元のVCL NALはfMP4往復でバイト照合します。

| 系列 | 分母指数（Y/色差） | 符号化されたP1の重み・オフセット（Y、Cb、Cr） | P1のマクロブロック |
| --- | --- | --- | --- |
| `luma_fade` | 0 / 0 | (1, +12)、既定、既定 | 全920スキップ |
| `color_fade` | 0 / 0 | (1, +12)、(1, +8)、(1, −10) | 全920スキップ |
| `color_gain` | 3 / 3 | (7, +4)、(7, +16)、(9, −16) | 全920スキップ |
| `color_gain_pan` | 3 / 3 | (7, +4)、(7, +16)、(9, −16) | 857スキップ、63個のP16×16。MB625の4グループに8×8輝度残差 |

`color_gain_pan` では輝度2画素・色差1画素だけ左に移動し、x=400..415、y=240..255の輝度を3増やします。IDRから342,771表示サンプルが変化します。4系列の12画像で、表示領域4,147,200サンプルと、各画像更新後の符号化参照4,239,360サンプルがFFmpegと完全一致しました。各P2の表示画素と符号化領域は直前のP1と一致します。

固定QP 18の `color_gain_tail` は、P1までは同じネイティブバイトを使います。P2の14バイトNALの末尾は `0x2f` で、停止後の非ゼロ整列により拒否します。同じ入力をx264の番号7〜9で符号化し、強制IDRからのGOPを丸ごと抽出した `color_gain_shifted` では、P1は全バイト一致し、P2の唯一の差は末尾 `0x2e` です。この3画像も表示1,036,800サンプル・符号化1,059,840サンプルが一致します。不正な分母を含む切断Pヘッダーと、整列違反のネイティブP2を各々拒否した後、同じデコーダーで正常なPを再試行します。 [CABAC末尾の検証](h264-cabac-tail.md)

## 再現と対応範囲

```sh
weighted_dir="$(mktemp -d)"
python3 -B modules/media/testdata/avc_cabac_weighted_p/generate.py "$weighted_dir"
ffmpeg -nostdin -loglevel info -i "$weighted_dir/color_gain_pan.mp4" \
  -c:v copy -bsf:v trace_headers -f null -
NICO_AVC_CABAC_WEIGHTED_P_TESTDATA="$weighted_dir" \
  v -prod -cc gcc -d media_reference test modules/media/avc_weighted_p_test.v
```

試験は重みの符号と丸め、上下のクリップ、色差平面の位置、分母と明示値の境界、途中で切れたCrオフセット、予約PPS値を検査します。合成素材と参照画素はオフラインで生成します。公開するのはソース、試験、生成手順です。

x264の既定設定で生成した合成対照では、PPSの `weighted_pred_flag=1` と `weighted_bipred_idc=2` を通過します。SPSはPOC type 0、最大参照画像4で初期化を通過します。先頭サンプルのSEIを処理し、厳格モードではIDRのCABAC末尾で拒否します。明示した末尾互換モードではIDRとPを照合済みです。系列にはBスライスもあります。Bの画素復号と重み付き双方向予測、5枚以上の参照、参照リスト変更・適応参照マーキング、複数スライスは対象外です。CABAC末尾の厳格な検証も引き続き適用します。実配信の再生は未検証です。 [POC type 0の重み付きP照合](h264-poc0.md)・[2枚参照の重み付きP照合](h264-cabac-multiref.md)・[4枚参照の照合](h264-cabac-fourref.md) [アクセスユニットの照合](h264-access-unit.md)
