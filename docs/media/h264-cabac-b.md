# High CABAC の非参照 B スライス

純 V の `AvcDecoder.decode` は、プログレッシブ 8 ビット 4:2:0 の High CABAC で、`B_L0_16x16` と `B_L1_16x16` だけを含む残差ゼロの非参照 B を復号します。1画像1スライス、最大40×23マクロブロック、POC type 0、`cabac_init_idc=0`、`weighted_bipred_idc=0` が条件です。L0・L1は既定リストで各1枚を使います。動きベクトルの算出と補間、スライス QP によるデブロッキング、表示クロップは既存の予測・フィルター処理を共有します。 [ITU-T H.264 V15 §§7.3.3、7.3.5、8.4、8.7、9.3、Tables 9-14・9-37・9-39・9-41](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

## 参照と表示順

B の復号時に保持している短期参照はちょうど2枚とし、B の両フィールド POC が前後のアンカーに厳密に挟まることを確認します。この場合の既定リストの先頭は L0 が過去側、L1 が未来側です。直前に復号した参照画像を基準に POC を算出します。同じアンカー対で受理する B は1枚です。B は成功時も失敗時も参照画素、参照 POC、次の参照 `frame_num` を保持します。失敗時は同じアンカー対の B を再試行できます。SPS のプロファイル制約または VUI がこの並べ替えを禁止するときは拒否します。 [ITU-T H.264 V15 §§7.4.2.1.1、7.4.3、8.2.1.1、8.2.4.2.3、Annex E.2.1](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

API に渡すサンプルの順序は DTS に従う復号順です。戻り値は入力の PTS を保持します。例えば最初の P は B より先に返ります。表示順のバッファリングと出力時刻の制御はアプリ側の作業です。

## エンコーダ出力と照合

FFmpeg 7.1.5、libx264 r3108（`31e19f9`）で `testsrc2` の1枚から 640×360・30 fps の合成系列を作成しました。2枚のアンカーで内容を少し横にずらし、その復号画像を16×16単位で交互に使う中間入力を作っています。厳格なCABAC末尾を持つ完全な GOP を、2回目の強制 IDR からストリームコピーで取り出します。生成器は、元の MP4 と fMP4 の選択パケットの SHA-256 が一致することを確認します。エンコーダーのオプションと QP31 の追従 P の選び方は生成器に記録しています。 [合成素材の生成器](../../modules/media/testdata/avc_cabac_b/generate.py)・[x264 r3108](https://github.com/mirror/x264/tree/31e19f9)

| 項目 | 実測 |
| --- | --- |
| 復号順、POC | IDR 0、P 4、非参照 B 2、P 6 |
| B の実際の構文 | 920 MB 中、L0 776・L1 144。全 MB の使用 MV と CBP はゼロ。スライス QP18 |
| 表示領域と符号化領域 | 全4画像、640×360 の 1,382,400 サンプルと 640×368 の 1,413,120 サンプルがそれぞれ FFmpeg と一致 |
| フィルター対照 | FFmpeg の `-skip_loop_filter noref` で B の 1,482 サンプルが変化。ゼロ残差かつ全 MV がゼロなので、強度が生じるのは異なるアンカーを使う MB の境界 |
| 参照の保全 | 追従Pは全920 MBがスキップ。Bを復号した場合と飛ばした場合で、追従Pの全画素と更新後のDPBが一致 |
| fMP4 の SHA-256 | `65c1ff24d0b266cf6cbe99458954601035509117974c4abb6c2c961f4720d32b` |

Astra は FFmpeg のマクロブロック計測と ITU-T の表から実装した独立算術トレースで、参照リストの使用数、ゼロ残差、CABAC の終端ビンと停止ビットを照合しました。純 V 試験には、別リストの近傍を使うと符号付き MVD の算術復号結果が変わる単体ベクトル、前後関係、参照リスト変更、SPS 制約、非対応 MB 型、破損した整列ビットの拒否が含まれます。画素単位の外部照合は、ゼロ MV の B に限定します。

```sh
b_dir="$(mktemp -d)"
au_dir="$(mktemp -d)"
python3 -B modules/media/testdata/avc_cabac_b/generate.py "$b_dir"
python3 -B modules/media/testdata/avc_access_unit/generate.py "$au_dir"
NICO_AVC_CABAC_B_TESTDATA="$b_dir" NICO_AVC_ACCESS_UNIT_TESTDATA="$au_dir" \
  v -cc gcc -d media_reference test modules/media/avc_access_unit_test.v
```

## 既定 x264 の阻害条件

[既定 x264 の合成系列](h264-access-unit.md)は厳格モードで IDR の CABAC 末尾が先に不適合になります。既存の明示的な I/P 末尾互換設定で IDR と P を復号すると、非参照 B のヘッダーは `weighted_bipred_idc=2` により拒否されます。独立トレースでは、このBの最初のMBが `B_L1_16x16` と色差残差（CBP 32）を使用し、直後に B_Skip が現れました。B の CABAC 末尾には、I/P の互換設定を指定したときも厳格な検証を適用します。

B_Skip、direct、明示双予測、B の分割・イントラ・残差、重み付き双予測、参照 B、複数のアクティブ参照、リスト変更は対象外です。次の検証区切りは、明示 B の色差残差を持つ独立した系列か、別に絞った direct の系列で、画素と追従参照を照合することです。FFmpeg と x264 はオフラインの試験用で、実行時の復号は純 V です。
