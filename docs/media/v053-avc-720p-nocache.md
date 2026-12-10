# V 0.5.3の通常ビルドと `-nocache` の720p A/V比較

固定対照は `926410d6689d26145b722c684c6cdd2317094222`。[2コア分離診断](v053-avc-720p-affinity.md)のソースを変更せずに、同じV 0.5.3 c53fad0、GCC 14.2.0、`-prod -arch amd64 -cc gcc -cflags '-fno-lto' -d hd_index_probe`、既定GCでビルドした。比較版だけに `-nocache` を加え、別のビルドキャッシュと同じ公式コンパイラを使った。

同じstock x264の720p・30 fps・24秒合成HLSを使用した。2秒・4秒の固定GOPに各720枚、音声はAAC 1,126 AU。映像キュー8・12枠、AACは8枠。Linux x86-64のAMD EPYC 9V74環境で、ゲストから見て同一NUMAノード内で異なるコアIDのCPU 0にAVC、CPU 1にAACを固定した。各レーンの消費スレッドも同じCPUへ固定し、プローブがaffinityを照合した。ホストの物理配置は未確認。

各条件を2回ずつ直列測定し、後半はビルドと条件の順を反転した。PTSまでの準備を、消費が1 msより遅れた件数から分けた。ハッシュ・PCMの全出力は別の照合試行で行い、CSVは定時計測の終了後に出力した。AVCの索引、AAC、復号・入力の上限、先読みとPTS時計は両版で同一。

## ビルドと生成コード

| OSとビルド | 初回 | 同じキャッシュで再ビルド | バイナリ |
| --- | ---: | ---: | ---: |
| Linux 通常 | 33.959秒 | 2.658秒 | 2,321,208 B |
| Linux `-nocache` | 21.479秒 | 17.387秒 | 1,402,352 B |
| Windows 通常 | 39.180秒 | — | 2,366,479 B |
| Windows `-nocache` | 17.737秒 | — | 1,363,802 B |

Linuxはビルドごとに新規キャッシュから始め、再ビルドは順序を反転した。各値は1回の壁時計観測。Linuxでは各モードとも初回と再ビルドのバイナリSHA-256が一致した。Windowsは `windows-2022` のMinGW x64 GCC 14.2.0。Linux専用の索引・CPU affinityフラグを外した共通の分離VODプローブを両版でビルドし、360pの正常系48枚・75音声AUと境界対照を各版で実行した。Windowsの速度・GUI・物理音声出力は未計測。[Windows CI](https://github.com/sh4869221b/niconico-desktop-v/actions/runs/48479505070/job/148923279418)

Linuxは両版とも GCC 最終引数の `-O3 -flto … -fno-lto` の順でLTOを無効にした。通常版は主Cと21オブジェクトをリンクし、`media` と `builtin` の別オブジェクトにLTOセクションはなかった。`-nocache` では両モジュールが主Cと同じ翻訳単位に入り、残りはGC等の5オブジェクトだった。

生成Cの `half_raw` と `avc_predict_plane_into` は各6箇所、`aac_imdct` は4箇所の検査付き `array_get` を両モードで使用した。最終ELFでの直接の `array__get` 呼び出し箇所は以下の通り。単一翻訳単位の機械語にも、範囲分岐と `panic_n2` への呼び出しが残った。AACの `math__cos` ラッパーも単一翻訳単位では展開され、libmの `cos` 呼び出しは残った。

| ELF関数 | 通常 | `-nocache` |
| --- | ---: | ---: |
| `AvcReferencePlane.half_raw` | 8 | 0 |
| `AvcReferencePlane.luma` | 2 | 0 |
| `avc_predict_plane_into` | 6 | 0 |
| `aac_imdct` | 4 | 0 |

## 2コアでの定時消費

各条件の2回の範囲を示す。枚数・最大消費遅れ・ワーカーCPU時間の対は映像／AACの順。

| GOP | 映像枠 | ビルド | 起動猶予 ms | 壁時計 秒 | PTS未準備 枚／AU | 最大消費遅れ ms | 消費が1 ms超 遅れ 枚／AU | ピークRSS MiB | ワーカーCPU 秒 |
| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 2 | 8 | 通常 | 235–268 | 24.27–24.47 | 462–631 / 0 | 279.1–535.0 / 9.5–31.0 | 475–630 / 132–334 | 48.4–55.6 | 23.00–23.86 / 15.40–15.86 |
| 2 | 8 | `-nocache` | 194–209 | 24.19–24.21 | 0 / 0 | 11.3–22.9 / 6.3–49.1 | 20–21 / 68–121 | 48.4–55.6 | 18.47–18.51 / 11.52–11.70 |
| 2 | 12 | 通常 | 360–377 | 24.36–24.48 | 0–145 / 0 | 5.4–221.0 / 13.8–23.9 | 17–168 / 34–200 | 56.4–65.2 | 23.11–23.48 / 15.14–15.44 |
| 2 | 12 | `-nocache` | 274–295 | 24.27–24.30 | 0 / 0 | 6.5–12.9 / 6.9–13.4 | 15–17 / 38–92 | 56.6–63.9 | 17.93–18.13 / 11.08–11.62 |
| 4 | 8 | 通常 | 246–268 | 24.25–24.63 | 152–578 / 0 | 123.4–484.5 / 9.7–27.5 | 174–581 / 223–369 | 49.1–49.3 | 23.03–23.58 / 14.94–15.28 |
| 4 | 8 | `-nocache` | 181–184 | 24.18 | 0 / 0 | 8.7–63.0 / 5.0–50.0 | 19–100 / 49–64 | 48.5–48.6 | 17.80–18.16 / 11.32–11.42 |
| 4 | 12 | 通常 | 367–401 | 24.37–24.40 | 0 / 0 | 4.4–44.4 / 6.8–72.0 | 20–25 / 69–149 | 56.9–57.2 | 23.19–23.21 / 15.24–15.49 |
| 4 | 12 | `-nocache` | 282–286 | 24.28–24.29 | 0 / 0 | 4.6–7.9 / 8.2–19.7 | 15–96 / 53–55 | 54.9–56.5 | 18.00–18.28 / 11.43–11.53 |

通常版では映像とPCMがすべてPTSまでに準備できたのは3/8試行、`-nocache` では8/8試行。対応する各組でワーカーCPUがAVCは19.5–23.0%（中央値22.5%）、AACは23.6–26.8%（中央値25.6%）減った。消費遅れを全出力1 ms以内に収めた試行は両版とも0件。ヘッドレスで観測した `-nocache` の最大消費遅れは映像63.0 ms、AAC 50.0 msだった。

別の照合試行で両GOP・両版の全720枚がFFmpegの全可視画素と一致した。全1,126音声AUのDTS/PTS・持続時間と出力順も独立照合し、1,153,024ステレオPCMフレームは両ビルド間でバイト一致、FFmpegとの最大差は1 LSB。定時計測の全16試行でもDTS/PTS・持続時間と出力順を照合した。

## 狭い再現対照と候補

単一翻訳単位の同一生成Cを記録済みGCC引数で再リンクし、比較側では検査付き `array__get` の定義にだけ `noinline` 属性を付けた。属性以外の検査式・復号処理は同じで、`half_raw` の直接呼び出しは0箇所から8箇所に戻った。CPU 0固定、各版30枚のウォームアップ後、2秒GOP冒頭120枚を索引付きAVC診断で順序交換した。AVC呼び出し累計は無変更版で2.915 / 2.940秒、属性版で3.372 / 3.213秒。中央値は12.5%増えた。AVCの差の一部を説明する対照で、AAC側での各要因の寄与は未分離。

純V側で絞れる候補は、画面内であることを既存のフットプリント検査で確認した輝度の対角補間で、符号付きの水平6タップ中間値をブロック内の隣接出力行で再利用すること。現状の `half_diagonal` は出力画素ごとに重なる水平タップを再計算するため、チェック付きアクセスを減らす余地がある。端のクリップ経路と垂直段の丸めを保つ前提で、候補の速度や等価性は今回未計測。既定のビルドフラグは維持した。生成Cの属性試案は診断専用。

## 再現

[元の診断の手順](v053-avc-720p-affinity.md#再現手順)でVと2本の素材を用意する。以下の `/tmp/v-cached` と `/tmp/v-nocache` は、同じVと公式UIを別のキャッシュに導入したルート。例では2秒GOP、8枠を測る。4秒GOPと12枠も同様に測定し、後半では構成とビルドの順を反転する。

~~~sh
python -B tools/toolchain/development.py --root /tmp/v-cached v -- -prod -arch amd64 \
  -cc gcc -showcc -cflags '-fno-lto' -d hd_index_probe -o /tmp/cached tests/standard_vod/probe
python -B tools/toolchain/development.py --root /tmp/v-nocache v -- -prod -arch amd64 \
  -cc gcc -showcc -cflags '-fno-lto' -d hd_index_probe -nocache -o /tmp/nocache tests/standard_vod/probe
fixture=/tmp/hd-fixtures/720-2s-motion
n=0
for mode in cached nocache nocache cached; do
  n=$((n+1))
  taskset -c 0,1 "/tmp/$mode" --paced-720p "$fixture/hls" "/tmp/trial-$n" 8 0 1 > "/tmp/trial-$n.log"
done
for mode in cached nocache; do
  taskset -c 0,1 "/tmp/$mode" --paced-720p-audit "$fixture/hls" "/tmp/audit-$mode" 8 0 1 > "/tmp/audit-$mode.log"
done
python -B tests/standard_vod/native_av_pacing.py "$fixture" \
  --run /tmp/trial-1 --run /tmp/trial-2 --run /tmp/trial-3 --run /tmp/trial-4 \
  --run /tmp/audit-cached --run /tmp/audit-nocache
objdump --disassemble=media__avc_predict_plane_into /tmp/cached
objdump --disassemble=media__avc_predict_plane_into /tmp/nocache
~~~

生成Cを比較するには、通常版は `v3cache` の `media_*.c` を使い、単一翻訳単位版は別ルートで同じオプションに `-o /tmp/nocache.c` を指定する。出力先は毎回新規ディレクトリにする。
