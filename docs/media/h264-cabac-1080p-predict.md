# 1080p30 AVC 動き補償の1コア検証

固定対照は4×4逆変換を改善した `bfa883c68b3175dcb52f1e8cff8dd38f53e73d75` です。[1080pプローブ](h264-cabac-1080p-probe.md)の未編集のスクロール系列 `low` と `testsrc2` 系列 `medium` を使います。両方とも High CABAC、1920×1080、30 fps、各20画像で、計測は既存の1080pプローブと最終整列オプションを使用します。

## I・P・B画像別の負担

固定対照を V `0c3183c` でビルドし、CPU 0で `medium` の最初の20画像をウォームアップして、後続3反復を計測しました。復号ループにはCABAC、予測、残差再構成が含まれます。デブロッキング時間は別のセルに示します。ソース計装は時間比較用のバイナリから外しています。

| 画像 | 画像数 | 復号ループ中央値 | デブロッキング中央値 | 画像内の整数位置、輝度／色差 |
| --- | ---: | ---: | ---: | ---: |
| I | 3 | 44.97 ms | 5.65 ms | 動き補償なし |
| P | 24 | 26.33 ms | 6.57 ms | 89.87%／89.28% |
| B | 33 | 42.19 ms | 7.49 ms | 95.68%／95.47% |

整数位置の比率はウォームアップ込みの80画像で、予測区画の面積を累積したものです。双方向予測は参照ごとに数えています。低負荷の `low` はI／P／Bのループ中央値が25.32／15.21／27.65 msでした。

別の固定対照ビルドで、FFprobeのPTSと画像種別を使い、種別ごとに `decode` 内だけ gprof のサンプリングを有効にしました。各種別の4プロセスを集計すると、IのCABAC regular・renormalize 合計が27.95%、PではCABACの同2関数が21.78%、`avc_predict_plane_into` が11.04%でした。Bでは同じ予測関数が11.98%で、名前が得られた復号関数の中で最大でした。BのCABACの同2関数は合計13.18%でした。関数への帰属にはGCCのインライン化とプロファイル計装の影響があります。 [GNU gprof](https://sourceware.org/binutils/docs/gprof/)

## 候補と採用判定

候補は画像内の整数位置で使うコピーに限定しました。参照面と出力面の矩形終端を `i64` で各1回検査し、従来の `copy` と同じ組み込みの `vmemmove` で同じ順に行を移します。参照と出力のストライドは独立しています。Astra は整数位相の既存ガード、矩形範囲、各行の要素アドレス、Bの一時バッファーを独立レビューしました。

Cloud Linuxの AMD EPYC 9V74、CPU 0固定、GCC 14.2.0、`-prod -cc gcc` で比較しました。各プロセスで1回のウォームアップ後に同じ20画像を3回復号し、AB／BAの順を組ごとに交替しました。時間は各プロセスの3回の中央値を取り、各側の中央値を示します。画像p95は各プロセス60画像のp95の中央値、最大RSSは測定プロセスで最大の `VmHWM` です。

| V・合成系列 | ウォール ms／20画像 | スレッドCPU ms／20画像 | 画像p95 ms | 最大RSS KiB |
| --- | ---: | ---: | ---: | ---: |
| 0.5.1・スクロール | 622.12 → 581.67 | 622.09 → 581.48 | 41.34 → 37.33 | 52,836 → 61,048 |
| 0.5.1・`testsrc2` | 905.87 → 815.70 | 905.69 → 810.60 | 57.30 → 49.37 | 61,112 → 61,116 |
| 0.5.2・スクロール | 640.57 → 580.22 | 637.36 → 580.20 | 42.25 → 37.88 | 63,452 → 63,444 |
| 0.5.2・`testsrc2` | 887.78 → 804.45 | 882.76 → 804.13 | 54.69 → 48.98 | 62,268 → 62,260 |

V 0.5.1（`0c3183c`）の変更前後比較では各6組すべてで短縮し、スクロールの組内差は −9.32〜−4.37%、`testsrc2` は −14.79〜−2.71%でした。前回ビルドした固定対照のバイナリを両側に置いた先行4組ではそれぞれ −12.08〜+17.99%、−3.54〜+2.50%でした。スクロールの61,048 KiBは変更側の1プロセスでも観測され、対照だけの比較でも同じ値が出ました。変更前後のRSS中央値は52,826 → 52,824 KiBでした。

V 0.5.2（`7647ce1`）の別枠では、各系列で同一バイナリ4組と変更前後4組を交互に実行しました。同一バイナリでの組内差はスクロール −2.21〜+6.68%、`testsrc2` −6.08〜+3.87%でした。変更前後ではスクロール −13.20〜−7.51%、`testsrc2` −15.48〜−7.83%で、各4組すべてが短縮しました。両コンパイラで再現したため、この候補を採用しました。V 0.5.2の20画像単位の速度はスクロール34.47 fps、`testsrc2` 24.86 fpsです。計測範囲は復号と返却時のクロップで、GUI、描画、音声同期、実機の時間は測定対象外です。

## 回帰検証

`parse_init`、`demux_fragment`、`AvcDecoder.decode` を通し、既存の360p・720p・1080p素材の受理・拒否とFFmpeg参照画素を比較します。720p・1080pのDTS・PTSと表示順、1080pの符号化面と表示面、寸法、参照数、入力長、CABACビン枠と失敗後の再試行も検査します。追加の単体試験は、配列スライスから最後の符号化行を読む負の水平MV、出力の行間、連続した一時バッファー、短い参照と出力、32ビットを超える矩形終端を対象とします。

V 0.5.1のLinux既定・最適化・UBSanは各19ファイルが合格しました。V 0.5.2では最適化したアクセスユニットとインター予測の試験2ファイル、ASanでインター予測1ファイルが合格しました。Windows x64向けのアクセスユニット試験は MinGW でクロスリンクし、Vが生成したWindows標準ライブラリ部の宣言に警告が出ました。

## 再現

作業ブランチのルートで実行します。`compiler` は各コンパイラを個別に指定し、同じコンパイラ内で比較します。[V 0.5.2リリース](https://github.com/vlang/v/releases/tag/0.5.2)

```sh
tmp="$(mktemp -d)"
mkdir "$tmp/base" "$tmp/fixtures"
git archive bfa883c68b3175dcb52f1e8cff8dd38f53e73d75 | tar -x -C "$tmp/base"
bench=modules/media/testdata/avc_cabac_1080p
python3 -B "$bench/generate.py" "$tmp/fixtures"

compiler=v
"$compiler" -path "$tmp/base/modules|@vlib|@vmodules" -prod -cc gcc \
  -o "$tmp/before" "$tmp/base/$bench/bench.v"
"$compiler" -path "$PWD/modules|@vlib|@vmodules" -prod -cc gcc \
  -o "$tmp/after" "$bench/bench.v"
python3 -B "$bench/compare.py" "$tmp/before" "$tmp/before" "$tmp/fixtures" --pairs 4
python3 -B "$bench/compare.py" "$tmp/before" "$tmp/after" "$tmp/fixtures" --pairs 6
python3 -B "$bench/compare.py" "$tmp/before" "$tmp/after" "$tmp/fixtures" \
  --pairs 4 --interleave-control

ffprobe -v error -select_streams v:0 -show_entries frame=pts,pict_type \
  -of csv=p=0 "$tmp/fixtures/medium.mp4" | sed '/^$/d' > "$tmp/medium.types"
```

区間タイマーは前回と同様に、コピーした固定対照の `avc_cabac_picture.v` と `avc_cabac_b.v` に置きます。`avc_predict_plane_into` で、画素数 `part.width * part.height` を、成分と `in_picture && frac_x == 0 && frac_y == 0` で分類します。gprof の種別分離では、コピーしたベンチマークを GCC の `-pg` でビルドし、`medium.types` をPTSで引き、指定したI/P/Bの `decode` の直前と直後に glibc の `moncontrol(1)` と `moncontrol(0)` を呼びます。同じ種別で4回の `gmon.out` を集計します。FFmpegはオフラインで合成素材の生成・独立照合に使用します。

参照回帰用の360p・720p素材は [整列互換性の再現手順](h264-strict-interop.md)で生成します。`work` はその手順で作ったディレクトリです。

```sh
export NICO_AVC_ACCESS_UNIT_TESTDATA="$work/360"
export NICO_AVC_CABAC_720P_TESTDATA="$work/720"
export NICO_AVC_STRICT_INTEROP_TESTDATA="$work/audit"
export NICO_AVC_CABAC_1080P_TESTDATA="$tmp/fixtures"
"$compiler" -prod -cc gcc -d media_reference test modules/media/avc_access_unit_test.v
"$compiler" -prod -cc gcc test modules/media/avc_inter_test.v
ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 "$compiler" -gc none -cc gcc \
  -cflags -fsanitize=address test modules/media/avc_inter_test.v
```
