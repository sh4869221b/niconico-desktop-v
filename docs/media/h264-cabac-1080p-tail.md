# 1080p30 testsrc2 の復号時間 p95

固定対照は整数動き補償改善後の `df1de1e0647ab6af443b713fb954341023e18c80` です。[1080pプローブ](h264-cabac-1080p-probe.md) の未編集の `medium.mp4` を使用しました。元の合成映像は動く `testsrc2`、x264 High CABAC、1920×1080、30 fps、20画像です。測定は既存の1080pプローブと最終整列オプションを使用します。V 0.5.2 `7647ce1` と GCC 14.2.0、`-prod -cc gcc`、Cloud Linuxの AMD EPYC 9V74 の CPU 0 に固定しました。 [V 0.5.2](https://github.com/vlang/v/releases/tag/0.5.2)

## 固定対照の区間と関数

区間記録を加えた対照の後半3反復で測りました。ループはCABAC、予測、残差再構成を含みます。デブロッキング時間は別に記録しました。

| 画像種別 | 計測画像数 | マクロブロック復号ループ中央値 | デブロッキング中央値 |
| --- | ---: | ---: | ---: |
| I | 3 | 44.19 ms | 5.62 ms |
| P | 24 | 25.01 ms | 6.36 ms |
| B | 33 | 37.15 ms | 7.01 ms |

別の対照ビルドをGCCの `-pg` で計装し、FFprobeのPTSで画像種別を特定して、指定した種別を `decode` する間だけgprofを有効にしました。各種別3プロセスで、`avc_cabac_renorm` と `Bits.read` の自己時間サンプルの合計はIで22.72%、Pで18.70%、Bで11.41%でした。GCCがインライン化した処理の一部は呼び出し元へ計上されます。区間計測とgprofは候補の時間比較から外しています。 [GNU gprof](https://sourceware.org/binutils/docs/gprof/)

## 候補

CABACの再正規化とバイパスの補充ビットだけを、1ビットずつの繰り返しから、1バイトまたは2バイトの窓から取り出す実装へ変更しました。1〜7ビットについて、入力が足りることを検査してから上位ビット順に同じ値を取り出し、物理カーソルを進めます。Astraはビット順、バイト境界、物理カーソル、切り詰め時のエラーと状態の保持を独立レビューしました。

## 時間比較

各プロセスは同じ20画像を1回ウォームアップして3回測定しました。p95は最近順位で求め、プロセスごとの値の中央値を報告します。各プロセスの60画像をFFprobeのPTSで分類しました。種別ごとのp50は中央値です。Iが3画像のため、Iのp95はそのプロセスのI画像の最大値です。条件ごとにAB／BAを交替し、同じ固定対照バイナリ同士の組と候補比較の組を交互に実行しました。

| 指標 | 固定対照 → 候補、10組 |
| --- | ---: |
| 20画像のウォール時間 | 823.35 → 769.34 ms |
| 20画像のスレッドCPU時間 | 820.75 → 763.95 ms |
| 画像時間 p50／p95 | 44.34 → 41.22 ms ／ 52.12 → 47.08 ms |
| I画像 p50／p95 | 51.68 → 47.07 ms ／ 52.13 → 48.60 ms |
| P画像 p50／p95 | 32.68 → 30.28 ms ／ 37.93 → 33.70 ms |
| B画像 p50／p95 | 45.61 → 42.37 ms ／ 52.50 → 47.80 ms |
| 最大RSS | 62,256 → 62,260 KiB |

最初に固定対照だけで行った4組のp95の組内差は −2.62〜+2.40% でした。交互測定の同一バイナリ10組では −9.81〜+35.79% で、候補比較10組では −21.47〜+7.18% でした。候補比較のp95は8組で短縮しました。

別の実行で引数の順番を入れ替え、候補自身を用いた同一バイナリ対照と変更前後を各8組測りました。固定対照 → 候補の20画像のウォール時間は854.90 → 788.32 ms、画像p95は57.10 → 51.00 ms、B画像のp95は67.12 → 58.55 msでした。画像p95は8組中7組で短縮し、残る1組は47.37%増加しました。候補自身の同一バイナリ対照の組内差は −6.92〜+13.89% でした。同じ組番号で算出した「候補比較の差 − 同一バイナリ対照の差」の中央値は、最初の測定で −12.26 パーセントポイント、追加測定で −10.93 パーセントポイントでした。2回の試行で短縮が再現したため候補を採用しました。画像p95は33.33 msを超えており、測定範囲は復号とクロップです。

## 回帰試験

`parse_init`、`demux_fragment`、`AvcDecoder.decode` を通し、360p・720p・1080pの受理・拒否とFFmpeg参照画素を検査しました。720p・1080pのDTS・PTSと表示順、1080pの符号化面と表示面、ビン枠や寸法の拒否、破損後の再試行を確認しました。補充窓の単体試験は全8開始位相と全7読取長を `Bits.read` と比較し、最終バイトの使い切り、切り詰め、空の入力とカーソルの保持も比較します。

固定対照のソースにもV 0.5.2で2件の試験側の問題を再現しました。Intraモードのビットマスクはバイト型のシフト量でビット8が落ち、`mixed_32x32` で447の期待値が191になりました。また、固定長配列を返す呼び出しの結果を `for ... in` で走査すると、生成されたCの `ret_arr` アクセスをGCCが拒否しました。テスト側でシフト量を `int` にし、配列を添字で全件検査することで、固定対照を使った対照でも元の期待値のまま両試験が通りました。

V 0.5.2のLinux既定・最適化・UBSanでは、それぞれ最初に17ファイルが合格し、試験側の修正後に失敗していた2ファイルを再実行して合格しました。Windows x64用のアクセスユニット試験はMinGWでクロスリンクし、Vが生成したWindows標準ライブラリの宣言に警告が出ました。

## 再現

```sh
tmp="$(mktemp -d)"
mkdir "$tmp/base" "$tmp/fixtures"
git archive df1de1e0647ab6af443b713fb954341023e18c80 | tar -x -C "$tmp/base"
bench=modules/media/testdata/avc_cabac_1080p
python3 -B "$bench/generate.py" "$tmp/fixtures"
v version  # V 0.5.2 7647ce1
v -path "$tmp/base/modules|@vlib|@vmodules" -prod -cc gcc -o "$tmp/before" "$bench/bench.v"
v -path "$PWD/modules|@vlib|@vmodules" -prod -cc gcc -o "$tmp/after" "$bench/bench.v"
python3 -B "$bench/compare.py" "$tmp/before" "$tmp/before" "$tmp/fixtures" \
  --core 0 --clip medium --pairs 4 --picture-types > "$tmp/aa.jsonl"
python3 -B "$bench/compare.py" "$tmp/before" "$tmp/after" "$tmp/fixtures" \
  --core 0 --clip medium --pairs 10 --picture-types --interleave-control > "$tmp/ab.jsonl"
python3 -B "$bench/compare.py" "$tmp/after" "$tmp/before" "$tmp/fixtures" \
  --core 0 --clip medium --pairs 8 --picture-types --interleave-control > "$tmp/reverse.jsonl"
```

`--core` には利用できるコアを指定します。gprofの種別分離とマクロブロック／フィルターの区間タイマーは [前回の動き補償検証](h264-cabac-1080p-predict.md) と同じ方式です。既存の360p・720p素材は [整列互換性検証](h264-strict-interop.md) から再生成できます。FFmpegは合成素材の生成と比較に使用します。

```sh
export NICO_AVC_ACCESS_UNIT_TESTDATA="$work/360"
export NICO_AVC_CABAC_720P_TESTDATA="$work/720"
export NICO_AVC_STRICT_INTEROP_TESTDATA="$work/audit"
export NICO_AVC_CABAC_1080P_TESTDATA="$tmp/fixtures"
v -prod -cc gcc -d media_reference test modules/media/avc_access_unit_test.v
v -cc gcc test modules/media/avc_cabac_test.v modules/media/avc_cabac_nxn_test.v modules/media/avc_intra_test.v
```
