# 純 V AVCのキャッシュ版と単一翻訳単位の比較

基準は `28e7820b0e841e657424d366aaf95f865e490c20`。前回のstock x264 medium / CRF 23、1080p・2秒GOP・24秒の合成fMP4/HLSをそのまま使った。画素比較には720p・1080pの長尺素材を使用し、計時は指定した先頭区間を復号した。Linux x86-64、AMD EPYC 9V74、公式V 0.5.3 `c53fad0`、GCC 14.2.0、既定GC。AVCの計時からファイル読み込み、索引作成、画素ハッシュは外した。

## コンパイラ、フラグ、生成物

`strace -f -e execve` で、両方とも実行されたコンパイラが `/usr/bin/gcc` であることを確認した。最終コマンドはどちらも `-std=gnu11 -O3 -flto … -fwrapv … -fno-lto`。最後の `-fno-lto` が有効で、今回の差はLTOの有無では説明できない。

| ビルド | GCC入力とオブジェクト |
| --- | --- |
| 通常 | `media` と `builtin` の生成Cを別々に `-O3 -c -fno-lto` でコンパイル。最終呼び出しは主翻訳単位と21オブジェクト。実物の `media.o` と `builtin.o` に `.gnu.lto_*` セクションはない。 |
| `-nocache` | 同じVソースから `media`、`builtin`、主処理を一つの `src.c` に生成。最終呼び出しはそのCとGC等の5オブジェクト。 |

生成C上の輝度補間には両方に同じ `array_get` 呼び出しがある。最終ELFの `media__AvcReferencePlane__luma` に外部 `array__get` 呼び出しが13箇所残るのは通常版。単一翻訳単位ではこの関数内の外部呼び出しは0箇所。配列検査のVソースや受理ポリシーは変更していない。

## 同一CPUの反復と関数プロファイル

論理CPU 0、同一90枚。各版30枚のウォームアップ後、実行順を交代しながら3回ずつ直列実行した。下記の値は各実行でのAVC呼び出し累計。

| ビルド | 3試行（秒） | 中央値（秒） |
| --- | ---: | ---: |
| 通常 | 10.064 / 10.269 / 10.264 | 10.264 |
| `-nocache` | 4.723 / 4.957 / 4.775 | 4.775 |
| `-nocache -cflags '-fno-lto -fno-inline'` | 10.513 / 10.832 / 10.943 | 10.832 |

通常と `-nocache` は2.15倍差。単一翻訳単位のまま広くインライン化を抑制すると、通常版に近い時間に戻った。さらに同じ生成CとGCC引数を再実行し、`array__get` と `v_fixed_index` の定義だけを `noinline` にする対照を作った。このC改変は計測専用で、リポジトリには含めない。

論理CPU 0で20枚ずつのウォームアップ後、同じ先頭60枚を実行順を交換して2組測った。無変更の生成Cは3.587秒・3.149秒、2関数を `noinline` にした生成Cは6.607秒・6.729秒。中央値は3.368秒から6.668秒に増えた。境界検査関数の実装と検査条件は同一で、属性だけを変更した。

同じ1080pの120枚を別の `-pg` ビルドで測った。以下は関数自身のサンプル比率と、観測された非インライン呼び出し回数。プロファイル用の計装は上の実時間には含めていない。インライン化によりサンプルの帰属先が変わる。

| 関数 | 通常 自身の比率 | `-nocache` 自身の比率 |
| --- | ---: | ---: |
| 輝度補間 `AvcReferencePlane.luma` | 14.21% | 6.37% |
| `avc_predict_plane_into` | 10.95% | 9.56% |
| デブロック強度 `AvcDeblockPicture.strength` | 9.11% | 個別サンプルなし |
| 平面デブロック `AvcDeblock.plane` | 8.70% | 12.39% |
| B予測の合成 `AvcBWeights.combine` | 8.53% | 6.02% |
| `array__get` | 6.44% | 個別サンプルなし |
| `v_fixed_index` | 4.64% | 6.55% |

通常版の `array__get` は約13.31億回、`v_fixed_index` は約7.53億回。単一翻訳単位では前者の個別呼び出しを観測せず、後者は約4.34億回だった。配列アクセスヘルパーの展開が主要因の一つであり、各ヘルパー単独の寄与や残りの差の完全な内訳は確定していない。

## デブロックの一箇所の試案

通常版の逆アセンブルでは `strength` の呼び出し直前に44ワード（352 B）を `rep movsq` で渡す。120枚のgprofではこの関数を約6,195万回呼んだ。読み取り専用のV参照を受ける一行の試案では、このコピーを生成しない。境界強度の計算、入力検査、デブロックの順序、復号の既定値は同じ。

他の試験プロセス終了後に論理CPU 1を固定し、同じ1080pの60枚を通常ビルドで3組計測した。試行順は通常→試案、試案→通常、通常→試案。通常の値を左に揃えると6.900→6.377、6.445→6.331、6.627→6.364秒。中央値は6.627→6.364秒（3.96%短縮）。続けた通常バイナリ同士の対照は6.628→6.662秒（0.52%差）。並行検証中に行った別の90枚の3組は10.513→9.420、12.996→10.857、10.497→10.348秒で、負荷を分けて扱った。

試案で720p・1080pの固定長尺素材をFFmpegと照合し、360pの通常VODも48枚すべての画素・表示順・DTS/PTSが一致した。音声差は最大1 LSB。1行の変更をこの検証ブランチに収めた。

## Windowsの範囲

`windows-2022` の既存CIの正常経路で、固定合成HDのFFmpeg照合と境界を検証した。720pの48枚、1080pの40枚の全画素・表示順・DTS/PTS、PCM、両シーク境界が一致し、512 KiBちょうどを受理、実長またはMP4宣言が範囲を超える映像と256 KiBを超える音声を拒否した。Linux専用の固定ファイル記述子・`statx`・`pread`による索引読み込みはWindowsに移植しておらず、Windows CIでは実行していない。

[変更前のWindows x64対照](https://github.com/sh4869221b/niconico-desktop-v/actions/runs/48466934173/job/148881222047) · [検証ブランチのCI](https://github.com/sh4869221b/niconico-desktop-v/actions/workflows/v-avc480-probe.yml?query=branch%3Afeat%2Fv053-avc-cache-profile-20261210)

## 再現

[前回の素材と索引診断](v053-hd-indexed-read.md) の `1080-2s-motion` を用いる。ビルドごとに別の `development.py --root` を用意し、同じ公式Vを使用する。プロファイルを取る場合も別キャッシュを使用する。

```sh
strace -f -e trace=execve -s 65536 -o /tmp/hd-cc.log \
  python -B tools/toolchain/development.py v -- -prod -arch amd64 -cc gcc \
  -cflags '-fno-lto' -d hd_index_probe -o /tmp/hd-cache tests/standard_vod/probe
taskset -c 0 /tmp/hd-cache --indexed-1080p /tmp/hd-fixtures/1080-2s-motion/hls /tmp/hd-measurement 90
objdump --disassemble=media__AvcReferencePlane__luma /tmp/hd-cache
```

比較ビルドには `-nocache` を追加。生成Cを確認するときは単一翻訳単位に限って `-keepc` を追加し、通常版はそのフラグを付けず `v3cache` の `media_*.c` と対応するオブジェクトを調べる。局所対照は `strace` で得た最終GCC引数を、生成した `src.c` と同じ依存オブジェクトで再実行し、二つの定義にだけGCCの `noinline` 属性を付ける。関数プロファイルは両ビルドに `-cflags '-fno-lto -pg'` を付け、120枚の実行で得た `gmon.out` を `gprof -b` で読む。
