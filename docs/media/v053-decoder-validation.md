# 純 V AVC デコーダーの V 0.5.3 移行

固定対照は `0768ed9062a4ddbf169d01cfca1fdd6e3c13a2ec`。V 0.5.2 `7647ce1` と公式 V 0.5.3 `c53fad065b549fcb50406f59aeea1b1c320541af` を Linux x64、GCC 14.2.0、FFmpeg 7.1.5、libx264 r3108（`31e19f9`）で比較しました。0.5.3 の Linux x64 ZIP の SHA-256 は `e4af4b5a14bba7c070e1a0fdf504b28e96ed9a040a7c6ffdbe7d4c9fed7501e7` です。 [V 0.5.3 の変更点](https://github.com/vlang/v/releases/tag/0.5.3) [公式配布物とチェックサム](https://github.com/vlang/v/releases/expanded_assets/0.5.3)

## コンパイラの差と変更

固定対照を V 0.5.3 でビルドすると、既定・最適化・UBSan の各19試験ファイルがコンパイルで停止しました。最適化ビルドの `media_test.v` は後述する廃止予定 API で先に止まり、他は GCC が `AvcDecodedPicture.marking` の暗黙の既定値を展開した C を `array initialized from non-constant array expression` で拒否しました。生成された式はネスト内の固定長配列を `(i64[2]){0}` で初期化し、`remove_slots` の既定値 `[-1, -1]` も落としていました。AVCや試験素材から独立した次の再現は V 0.5.2 では通り、V 0.5.3 で同じ GCC エラーになります。Astra が両方のコンパイラと生成 C で確認しました。

```v
module main

struct Marking {
	adaptive bool
	slots    [2]int = [2]int{init: -1}
}

struct Picture {
	value   int
	marking Marking
}

fn picture() !Picture {
	return Picture{value: 3}
}

fn main() {
	p := picture()!
	assert p.marking.slots[0] == -1 && p.marking.slots[1] == -1
}
```

`marking Marking = Marking{}` と明示すると両版で実行でき、2つの番兵値を保ちます。デコーダーではこれに相当する内部フィールドの既定値1行だけを変更しました。既存の参照処理、公開 API、CABAC 検査、受理設定と資源上限は従来どおりです。

この変更後、V 0.5.3 の最適化ビルドは18/19試験ファイルが通り、残る `media_test.v` だけが廃止予定 API `os.execute` のコンパイラエラーで停止しました。FFmpeg 比較テストの呼び出しを、両版で使える `os.exec([]string)` に移しました。従来の映像・音声・HLS用引数と比較対象は同じです。

## 回帰試験

両方の V で同じソース、同じ合成入力とオラクルファイルを使用しました。Linux の既定・最適化・UBSan は各19試験ファイルです。UBSan は `halt_on_error=1` で実行し、GC の設定はコンパイラの既定値を使いました。全27個のフィクスチャ環境変数を設定し、`parse_init`、`demux_fragment`、`AvcDecoder.decode` を通して次を確認しました。

| 対象 | 両バージョンの結果 |
| --- | --- |
| 360p・104画像 | 復号順の連続受理数は厳格／従来整列／最終整列の順で `2/18/80`。高密度 IDR 枠ありは `2/24/93`、さらに P 専用枠ありは `2/25/104`。受理した表示・符号化面の Y/Cb/Cr は FFmpeg と一致。全104画像の DTS・PTS と表示順を FFprobe と照合。 |
| 720p・54画像 | 寸法オプション下で通常2系列は各 `0/4/24`、厳格用系列は `6/6/6`。受理画素、DTS・PTS、表示順を照合。 |
| 1080p・46画像 | 寸法オプション下でスクロール `0/2/20`、`testsrc2` `2/4/20`、厳格用 `6/6/6`。1920×1088の符号化面と1920×1080の表示面の画素、DTS・PTS、表示順を照合。 |
| 360p・上下2スライス | 厳格な終端での2スライス IDR → 単一スライス P の参照連鎖と別参照で画素が変わる対照を照合。帯内フィルター `idc=2` は2/8画像が厳格復号を通り全画素一致。残る6画像と帯間フィルター `idc=0` の全8画像を従来どおり拒否。DTS・PTSと帯境界も照合。 |
| 入力拒否と状態 | 破損・打ち切り・余分な末尾データ、寸法・参照数・NAL 長と個数・CABAC ビン枠、未完の2スライス画像、拒否後の参照保持と再試行を確認。 |

FFmpeg と x264 は合成と独立照合に使用しました。今回の実行範囲は Linux のデコーダーです。Windows アプリ、GUI、実機および実配信での挙動は未検証です。

360p の全組み合わせは、9系列についてテストの `avc_au_test_corpus_prefix` を既定枠・IDR 枠のみ・IDR と P の両枠それぞれで実行して確認しました。時刻の追加照合では `demux_fragment` が返す値を各 MP4 の FFprobe `packet=pts,dts` と比較し、PTS をソートした表示順を `frame=best_effort_timestamp` と比較しました。360p・720p・1080p・複数スライスの4組から再生成した44本の MP4 は検証入力とバイト一致しました。 [360p コーパスの入力と受理条件](h264-x264-verification.md)

## 1080p の復号時間

同じ修正済みソースを両版で `-prod -cc gcc` でビルドしました。両版とも GCC の `-O3 -flto` を使用しています。Cloud Linux の AMD EPYC 9V74 の論理 CPU 0 に固定しました。既存の1080pプローブと最終整列オプションを指定し、各プロセスで20画像のウォームアップ1回、計測3回を実行しました。CPU 時間は復号スレッドの時間です。各素材で V 0.5.2 の同一バイナリ対照と V 0.5.2／0.5.3 比較を3組ずつ交互に取りました。時刻計測の PTS も FFprobe と照合しています。 [1080p の素材生成条件](h264-cabac-1080p-probe.md)

表は V 0.5.2 → V 0.5.3 の結果です。実時間・CPU 時間・p95 は3組の中央値、RSS は3組の最大値です。

| 1080p素材（各20画像） | 実時間 ms | CPU 時間 ms | フレーム p95 ms | ピーク RSS KiB | fps |
| --- | ---: | ---: | ---: | ---: | ---: |
| スクロール (`low.mp4`) | 617.61 → 2,321.40 | 606.72 → 2,295.02 | 39.04 → 149.52 | 63,448 → 71,984 | 32.38 → 8.62 |
| `testsrc2` (`medium.mp4`) | 790.33 → 2,024.09 | 790.15 → 2,005.87 | 49.46 → 118.43 | 62,264 → 67,944 | 25.31 → 9.88 |

同一バイナリの組内実時間差はスクロール −6.6〜+5.8%、`testsrc2` +1.8〜+8.2% でした。版間の実時間差は全組で増え、スクロール +270.8〜+279.4%、`testsrc2` +131.7〜+164.8% でした。計測中に cgroup の CPU スロットリング回数は増えませんでした。1080p 単コア復号に明確な性能回帰があり、V 0.5.3 では両素材とも30 fpsに届きませんでした。性能差の処理別内訳は未特定です。

## 再現手順

作業ツリーのルートで Bash を使います。`v052` と `v053` には、それぞれ解凍した公式配布物内の `v` の絶対パスを設定します。公式 ZIP を `v_linux.zip` として保存し、0.5.3 は使用前に検証します。

```bash
printf '%s  %s\n' e4af4b5a14bba7c070e1a0fdf504b28e96ed9a040a7c6ffdbe7d4c9fed7501e7 v_linux.zip | sha256sum -c -
"$v052" version
"$v053" version
gcc -dumpfullversion
ffmpeg -version | head -n1
```

全フィクスチャは両版に同じものを渡します。公開素材は各ディレクトリの生成コードです。360p の既定 x264 系列を同じバイト列で生成するには、検証時と同じく5つの論理 CPU が見える状態で実行します。このとき x264 は7スレッドを自動選択しました。生成を1コアに固定すると自動スレッド数が変わり、一部の系列ではスライスも変わります。1コア固定は計測時に適用します。各テストが参照する変数は `rg -o --no-filename 'NICO_[A-Z0-9_]+_TESTDATA' modules/media -g '*_test.v' | sort -u` で確認できます。

```bash
set -e
work="$(mktemp -d)"
fixtures="$work/fixtures"
testdata=modules/media/testdata
for generator in "$testdata"/*/generate.py; do
  name="$(basename "$(dirname "$generator")")"
  case "$name" in
    avc_poc0) continue ;; # 重み付き P の素材を先に生成
    avc_intra) variable=NICO_AVC_TESTDATA ;;
    avc_inter_fractional) variable=NICO_AVC_FRACTIONAL_TESTDATA ;;
    avc_inter_residual) variable=NICO_AVC_RESIDUAL_TESTDATA ;;
    *) variable="NICO_${name^^}_TESTDATA" ;;
  esac
  python3 -B "$generator" "$fixtures/$name"
  export "$variable=$fixtures/$name"
done
export NICO_AVC_POC0_TESTDATA="$fixtures/avc_poc0"
python3 -B "$testdata/avc_poc0/generate.py" "$NICO_AVC_POC0_TESTDATA" \
  "$NICO_AVC_CABAC_WEIGHTED_P_TESTDATA/color_gain_pan.mp4"
export NICO_AVC_STRICT_INTEROP_TESTDATA="$fixtures/avc_strict_interop"
python3 -B "$testdata/avc_strict_interop/audit.py" "$NICO_AVC_ACCESS_UNIT_TESTDATA" \
  "$NICO_AVC_CABAC_720P_TESTDATA" "$NICO_AVC_STRICT_INTEROP_TESTDATA"

unset VFLAGS VTEST_ONLY VTEST_RUN_ONLY
export VJOBS=2 UBSAN_OPTIONS=halt_on_error=1
set_caches() {
  local root="$work/$1"
  mkdir -p "$root"/{modules,cache,v3cache,tmp,xdg}
  export VMODULES="$root/modules" VCACHE="$root/cache" V3CACHE="$root/v3cache"
  export VTMP="$root/tmp" XDG_CACHE_HOME="$root/xdg"
}

for version in v052 v053; do
  compiler="${!version}"
  for mode in default optimized ubsan; do
    set_caches "$version-$mode"
    options=()
    case "$mode" in
      optimized) options=(-prod) ;;
      ubsan) options=(-cflags -fsanitize=undefined) ;;
    esac
    "$compiler" -stats -cc gcc -d media_reference "${options[@]}" test modules/media
  done
done
```

固定対照のソースでの失敗は、このツリーとは別のディレクトリに `git archive 0768ed9062a4ddbf169d01cfca1fdd6e3c13a2ec` を展開し、キャッシュ名を分けて同じコマンドで再現できます。上の最小例を `repro.v` として保存する場合は `"$v053" -cc gcc run repro.v` でコンパイル失敗を確認できます。

1080p の計測も同じ作業ツリーから両方の V でビルドします。`--core` には空いている1つの論理 CPU を指定します。

```bash
bench="$testdata/avc_cabac_1080p"
for version in v052 v053; do
  set_caches "bench-$version"
  compiler="${!version}"
  "$compiler" -path "$PWD/modules|@vlib|@vmodules" -prod -cc gcc \
    -o "$work/$version-bench" "$bench/bench.v"
done
python3 -B "$bench/compare.py" "$work/v052-bench" "$work/v053-bench" \
  "$NICO_AVC_CABAC_1080P_TESTDATA" --core 0 --pairs 3 --interleave-control --picture-types
```
