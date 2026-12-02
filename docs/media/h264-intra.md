# H.264 Baseline の圧縮イントラ復号

`media.decode_avc` は、fMP4 から取り出した単一の IDR スライスを、8 ビット 4:2:0 の Y、Cb、Cr 平面に復号します。圧縮マクロブロックでは CAVLC を読み、係数を走査順から整列し、逆量子化と整数逆変換を行います。その残差とイントラ予測を加算して 0〜255 にクリップします。デコード結果は入力の PTS と timescale を保持します。

| 項目 | 対応範囲 |
| --- | --- |
| ピクチャ | Baseline／Constrained Baseline（`profile_idc=66`）、プログレッシブ、8 ビット 4:2:0。SPS/PPS 各1個。POC type 0 または 2。クロップなし。VUI は HRD を含まないメタデータを構文消費する。 |
| スライス | fMP4 の AVC サンプルに長さ付き IDR NAL 1個。単一のラスタ順 I スライスで、デブロッキング無効。 |
| マクロブロック | `I_16x16` と `I_PCM`。輝度・色差の DC、水平、垂直、平面予測。予測モードが必要とする境界画素が欠ける場合はエラーにする。 |
| 残差と量子化 | 輝度 4×4 DC Hadamard と 4×4 AC、4:2:0 色差の 2×2 DC Hadamard と 4×4 AC。スライスとマクロブロックの輝度 QP は 0〜51、`mb_qp_delta` は −26〜25。色差 QP は PPS のオフセットと規格の変換表で算出する。 |
| 入力と演算の上限 | サンプル 4 MiB、AVC 設定 64 KiB、寸法は最大 1920×1088。圧縮マクロブロックを含む画像は最大512マクロブロック。CAVLC の `level_prefix` は最大15とし、係数数、ゼロの個数、逆変換とスケーリングの範囲を検査する。 |

I_NxN、CABAC、High プロファイル、P/B ピクチャ、複数スライス、デブロッキング有効、HRD 付き VUI は対応外です。一般配信と Windows での再生は今後の検証対象です。このモジュールのランタイム依存は V 標準ライブラリです。

構文と演算は ITU-T H.264（2024年8月版）の Table 7-11、§8.3.3–8.3.4、§8.5.8–8.5.12、§9.2 と Tables 9-5、9-7–9-10、Annex E.1.1 に基づきます。係数用の表は規格のビット割り当てから作成しました。 [ITU-T H.264](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

## 合成ベクトルの照合

`modules/media/testdata/avc_intra` の単一フレーム fMP4 は、Python で数式から生成した YUV420p を libx264 を含む FFmpeg 7.1.5 環境でエンコードして作成しました。`.yuv` は FFmpeg の参照復号を Y、Cb、Cr の順に格納しています。カメラ映像や配信由来の素材は含みません。標準テストは FFmpeg を起動せず、V で fMP4 から取り出して全画素を比較します。

| 合成画像 | QP | 照合箇所 |
| --- | ---: | --- |
| 16×16、輝度の左右で異なる定数 | 24 | CAVLC の単一係数と `total_zeros`、輝度 DC 逆変換、画面端の DC 予測 |
| 32×32、輝度・色差の勾配 | 36 | 複数マクロブロックの予測境界、輝度と色差の DC 残差 |
| 32×32、独立した輝度・色差の模様 | 18 | 複数係数とゼロラン、輝度と色差の AC 逆変換、`nC ≥ 8` を含む CAVLC の表選択 |
| 64×48、独立した輝度・色差の模様 | 42 | 12マクロブロックの走査、輝度と色差の DC/AC 残差 |
| 32×32、低 QP の勾配 | 24 | 対応外の `I_NxN` を含むスライスの拒否 |

標準の V テストをリポジトリルートから実行します。

```sh
v fmt -verify modules/media
v test modules/media
```

参照素材を再生成するには、Python 3 と libx264 付き FFmpeg を使います。下記の Linux シェル例は別ディレクトリに生成し、その参照画素と V の出力を照合します。

```sh
ref_dir="$(mktemp -d)"
python3 modules/media/testdata/avc_intra/generate.py "$ref_dir"
NICO_AVC_TESTDATA="$ref_dir" v test modules/media
```

Linux の V 0.5.1 と MinGW-w64 GCC 14.2 で Windows x64 向けの検証用 EXE をクロスリンクしました。実機実行の検証は未実施です。クロスリンクを再現するには、MinGW-w64 のコンパイラを PATH に置いて実行します。

```sh
build_dir="$(mktemp -d)"
v -os windows -gc none -o "$build_dir/avc_intra_test.c" modules/media/avc_intra_test.v
x86_64-w64-mingw32-gcc -std=gnu11 -municode \
  -o "$build_dir/avc_intra_test.exe" "$build_dir/avc_intra_test.c" \
  -ldbghelp -lws2_32 -ladvapi32
```
