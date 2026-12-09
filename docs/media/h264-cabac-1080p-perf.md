# 1080p30 AVC 復号の1コア測定

固定対照は `7e6e18e7afef487af3c94263740d51c3e268a523` です。[1080p プローブ](h264-cabac-1080p-probe.md)と同じ、未編集の x264 High CABAC 1920×1080、30 fps、各20画像を使用しました。`low` はスクロールするカラーバー、`medium` は `testsrc2` です。両系列とも既存の1080pプローブと最終CABAC整列オプションを指定しました。素材のハッシュ、厳格モードの拒否位置、独立参照の生成方法はプローブの文書に記録しています。

## 時間を占める処理

固定対照に一時タイマーを入れ、マクロブロック復号ループと復号後のデブロッキングを測りました。CPU 0固定で、先頭20画像のウォームアップ後、各系列60画像を集計しました。ループにはCABAC、予測、残差処理が含まれます。表の比率はこの2区間の合計に対する値です。

| 系列 | 復号ループ | デブロッキング | I／P／B ループ中央値 (ms) | I／P／B デブロッキング中央値 (ms) |
| --- | ---: | ---: | ---: | ---: |
| スクロール | 81.55% | 18.45% | 96.64／19.83／29.53 | 4.24／5.78／6.40 |
| `testsrc2` | 84.07% | 15.93% | 101.71／28.74／41.06 | 6.07／6.45／7.21 |

固定対照の gprof 平坦プロファイルでは、`avc_predict_plane_into` がスクロール22.30%、`testsrc2` 10.72%、`avc_inverse_row`、`avc_checked_row`、`avc_inverse_residual` の合計がそれぞれ16.19%と12.76%でした。`testsrc2` では CABAC の regular と renormalize が合わせて14.64%でした。GCC がインライン化した復号処理も `main__run` に計上されます。サンプル比率にはプロファイル計装の影響があります。 [GNU gprof](https://sourceware.org/binutils/docs/gprof/)

4×4逆変換の呼び出しを計数すると、ウォームアップ込みの各80画像で、AC係数が全ゼロの割合はスクロール97.10%（1,129,224／1,162,928）、`testsrc2` 67.99%（846,160／1,244,536）でした。ACが全ゼロなら2段の整数変換後の16要素が同一のDC値になるため、丸めたDCを直接16要素に設定します。非ゼロACがある場合は従来の2段の変換を実行します。Astra は符号付き16ビットの中間範囲、丸め前の上限、負値の丸め、エラーの順序を独立に確認しました。 [ITU-T H.264 V16 §8.5.12](https://www.itu.int/rec/T-REC-H.264-202606-I/en)

## 交互測定

Cloud Linux、AMD EPYC 9V74、CPU 0固定、V `0c3183c`、GCC 14.2.0、`-prod -cc gcc`。各プロセスで同じ20画像を1回復号してから3回測りました。独立した6組をAB／BA交互で実行しています。ウォール時間とスレッドCPU時間は各プロセスの3回の中央値を取り、6組の各側の中央値を示します。画像p95は各プロセスの60画像から算出し、6値の中央値を示します。RSSはプロセス全体の `VmHWM` の中央値です。

| 系列 | ウォール ms／20画像 | スレッドCPU ms／20画像 | 画像/秒 | 画像p95 ms | RSS KiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| スクロール | 771.03 → 665.12 | 769.24 → 662.96 | 25.94 → 30.07 | 53.07 → 41.84 | 52,826 → 52,824 |
| `testsrc2` | 972.38 → 904.60 | 963.97 → 900.26 | 20.57 → 22.11 | 65.81 → 58.12 | 52,888 → 52,880 |

ウォール時間はスクロール6/6組で9.6〜22.7%短縮し、`testsrc2` は5/6組で4.1〜9.7%短縮しました。`testsrc2` の残る1組は4.3%増加しました。最初の同一バイナリ4組では両素材を通じて、組内のウォール時間差が −19.6%から +3.3%までありました。6組のうち最大のRSSは、スクロールで52,836 → 52,836 KiB、`testsrc2` で61,104 → 61,112 KiBでした。

追加の4組では、同一バイナリの対照と変更前後の組を交互に測りました。対照のウォール時間差はスクロール −11.5〜+2.7%、`testsrc2` +0.04〜+7.3%でした。変更前後では全8組で短縮し、スクロール −24.2〜−11.2%（中央値 776.16 → 645.93 ms）、`testsrc2` −15.0〜−3.7%（1,012.26 → 896.58 ms）でした。最大RSSは候補のスクロール1プロセスで61,044 KiB、固定対照の `testsrc2` 1プロセスで61,112 KiBに達しました。各系列のRSS中央値の差は6 KiB以内でした。

スクロールは20画像単位の中央値で30 fps相当、画像p95はいずれも33.33 msを超えています。この入口で測る範囲はデマルチプレクス後の `AvcDecoder.decode` と返却時のクロップです。GUI、描画用の画素変換、音声同期、Windows実機の時間は測定対象外です。

## 復号の回帰検証

`parse_init`、`demux_fragment`、`AvcDecoder.decode` を通し、360pの104画像、720pの54画像、1080pの46画像を既存の整列ポリシー別の受理数と FFmpeg の参照画素で確認しました。720pと1080pでは DTS・PTS と表示順も確認し、1080pでは1920×1088の参照面と1920×1080の表示面を別々に比較しました。寸法・参照数・アクセスユニット長・CABACビン上限、破損入力を拒否した後の再試行も検査しました。4×4 逆変換には丸めの境界、範囲外のエラー、非ゼロACの対照を加えています。Windows x64用のアクセスポイント試験は MinGW でクロスリンクしました。

## 再現

作業ブランチのルートで実行します。`--core` には現在のCPU割り当てで使用できる同じコアを指定します。

```sh
tmp="$(mktemp -d)"
mkdir "$tmp/baseline" "$tmp/fixtures"
git archive 7e6e18e7afef487af3c94263740d51c3e268a523 | tar -x -C "$tmp/baseline"
bench=modules/media/testdata/avc_cabac_1080p
python3 -B "$bench/generate.py" "$tmp/fixtures"
sha256sum "$tmp/fixtures/"{low,medium,strict}.mp4

v -path "$tmp/baseline/modules|@vlib|@vmodules" -prod -cc gcc \
  -o "$tmp/before" "$tmp/baseline/$bench/bench.v"
v -path "$PWD/modules|@vlib|@vmodules" -prod -cc gcc \
  -o "$tmp/after" "$bench/bench.v"
python3 -B "$bench/compare.py" "$tmp/before" "$tmp/before" "$tmp/fixtures" --pairs 4 > "$tmp/aa.jsonl"
python3 -B "$bench/compare.py" "$tmp/before" "$tmp/after" "$tmp/fixtures" --pairs 6 > "$tmp/ab.jsonl"
python3 -B "$bench/compare.py" "$tmp/before" "$tmp/after" "$tmp/fixtures" \
  --pairs 4 --interleave-control > "$tmp/confirmation.jsonl"

v -path "$tmp/baseline/modules|@vlib|@vmodules" -prod -cc gcc -cflags '-pg' \
  -o "$tmp/profile" "$tmp/baseline/$bench/bench.v"
(
  cd "$tmp"
  for clip in low medium; do
    for repeat in 1 2 3 4; do
      taskset -c 0 ./profile "fixtures/$clip.mp4" final
      mv gmon.out "gmon.$clip.$repeat"
    done
    gprof -b -p ./profile gmon."$clip".*
  done
)
```

区間計測を再現する場合は、固定対照の `avc_cabac_picture.v` と `avc_cabac_b.v` で、マクロブロックの外側ループとデブロッキング呼び出しの前後に `time.sys_mono_now()` を置き、画像単位で差分を出力します。`avc_inverse_residual` で呼び出し回数とAC係数が全ゼロの回数を記録し、同じベンチマークで計数します。その計装ビルドは時間比較から外します。

画素、PTS、資源枠の再検証には [1080p プローブ](h264-cabac-1080p-probe.md)と [360p／720p 互換性検証](h264-strict-interop.md)の手順で作るフィクスチャを使います。`work` には互換性検証で作った3ディレクトリの親を指定します。

```sh
export NICO_AVC_ACCESS_UNIT_TESTDATA="$work/360"
export NICO_AVC_CABAC_720P_TESTDATA="$work/720"
export NICO_AVC_STRICT_INTEROP_TESTDATA="$work/audit"
export NICO_AVC_CABAC_1080P_TESTDATA="$tmp/fixtures"
v -prod -cc gcc -d media_reference test modules/media/avc_access_unit_test.v
v -cc gcc test modules/media/avc_intra_test.v
```

FFmpegとx264はオフラインの生成と照合で使用します。
