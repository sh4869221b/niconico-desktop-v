# Windows CIの720p A/V定時計測

比較元は `d8eb442e60635e3e3c40337af130a6f60893ae21`。既存のLinux診断と同じデコーダー・キュー・表示順を使い、Windows用にローカルファイルの範囲読み込み、affinityと時計を接続した。診断は `hd_index_probe` の明示ビルドに限定する。

## 入力の同一性

前回のFFmpeg 7.1.5の合成映像とAACを、Debian 13のCIで再生成する。Windowsジョブへ渡す前にLinuxの保存済み50ファイルSHA-256を照合し、Windows側でも同じ一覧を検証する。ファイル一覧のSHA-256は `ac28f10789db9c359b0612a8b81d60fc7db8ea9edd3ff54e6223004fa827ea7c`。次の値は各HLSレーンの初期化と全断片を連結したSHA-256。映像各720枚、AAC各1,126 AU。

| 720p・30 fps・24秒 | 映像 | AAC |
| --- | --- | --- |
| 2秒GOP | `dad4eca1e0a2b7b39901d90174ae106ce4fff785c9c1de9b0314cb7f9a469c3b` | `7d2ae47d769f82f5437a8c3aa499d8ccbd7a7e4e6468b5ba583a47b16b49ff1f` |
| 4秒GOP | `299f7bae7d8813656e9f846701952fbffa29a54141bfce90433d1b97baef9813` | `7b06a04fe949ab37aaeff8764f06cf2bf25a9b310837a792e229d76d85e80af3` |

## 診断の範囲

- Windowsのファイルハンドルは開いている間の書き込みと削除を共有しないモードで使用する。ローカルの通常ファイルを対象に、同じMP4索引と範囲、圧縮AU上限を確認して1件ずつ読む。WindowsでのI/Oはゲスト内のファイル読み込みで、Linuxの `pread` 実装から独立している。[Windowsのファイル共有モード](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-createfilew)
- ゲストのCPUコア情報から、プロセスで利用可能な同じプロセッサグループ内の別コアに属する論理CPUを選ぶ。AVC・AACの生産と消費をそれぞれ指定CPUへ固定し、Win32 APIでマスクと実行CPUを確認する。ホストの物理配置とNUCBOXは対象外。[コア情報の取得](https://learn.microsoft.com/en-us/windows/win32/api/sysinfoapi/nf-sysinfoapi-getlogicalprocessorinformation) · [スレッドaffinity](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-setthreadaffinitymask)
- 共通の壁時計はQPCで、消費側は高分解能の待機タイマーを使う。ワーカー合計のCPU時間は `GetThreadTimes` のカーネル時間とユーザー時間の和。AU単位のCPU時間と入力のCPU時間は計測対象外で、CSV・ログの該当するゼロは未計測を表す。AUごとの復号区間は壁時計で取得する。RSS欄は `PeakWorkingSetSize`。[WindowsのQPC](https://learn.microsoft.com/en-us/windows/win32/sysinfo/acquiring-high-resolution-time-stamps) · [待機タイマー](https://learn.microsoft.com/en-us/windows/win32/api/synchapi/nf-synchapi-createwaitabletimerexw) · [スレッドCPU時間](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-getthreadtimes) · [ピークワーキングセット](https://learn.microsoft.com/en-us/windows/win32/api/psapi/ns-psapi-process_memory_counters)
- 映像8・12枠の各条件を2回、AACは8枠。後半はビルドモードと構成の順を反転する。計時では全画素ハッシュとPCM書き出しを外し、両版・両GOPの独立照合は別試行で行う。PTS未準備と実際の消費時刻の遅れは分けて集計する。画面描画と物理音声出力は未計測。

## 予備試行とコンパイラの対照

最初の診断ではWin32呼び出しをローカルCヘッダーにまとめた。16回の定時計測と両版・両GOPの照合を完了し、映像・PCMのPTS未準備は両版とも0だったが、両方のGCCリンクが主CとGC等の5オブジェクトで、メディアはどちらも単一翻訳単位だった。Linuxで観測した翻訳単位の差を測るには、診断自体を修正する必要があった。V 0.5.3はこのようなユーザーのネイティブヘッダーを保守的に扱う。Win32呼び出しをVの直接バインディングへ移し、CIは通常版の `media_*.o` がリンクされ、比較版ではリンクされない場合だけ定時計測へ進む。[予備試行](https://github.com/sh4869221b/niconico-desktop-v/actions/runs/48481664171/job/148930830838) · [V 0.5.3のネイティブ入力とキャッシュ](https://github.com/vlang/v/blob/c53fad065b549fcb50406f59aeea1b1c320541af/doc/module_cache_native_inputs.md)

再生成を試した別ランナーではDebian aptのFFmpegが7.1.6に更新されており、8ファイルのSHAが違ったためWindows計測に進まなかった。比較では、7.1.5で前回のSHAを確認した予備試行の素材アーティファクトを読み取り専用で再利用し、転送後にも50ファイルを照合する。アーティファクトの保存期限後は、再生成時も同じSHAであることが必要になる。[SHA不一致で停止したCI](https://github.com/sh4869221b/niconico-desktop-v/actions/runs/48483567086/job/148936843099)

## 実比較の環境とビルド

`windows-2022` の同一ジョブで2版を実行した。ゲストの表示はIntel Xeon Platinum 8370C、2コア・4論理CPU。両版とも映像を論理CPU 0、AACを論理CPU 2に固定した。V 0.5.3 c53fad0とMinGW x64 GCC 14.2.0で、`-prod -arch amd64 -cc gcc -cflags '-fno-lto' -d hd_index_probe` を共通にし、比較側にだけ `-nocache` を加えた。GCCログで両方とも末尾の `-fno-lto` を確認した。通常版は `media_*.o` を含む21個、比較版はメディアを含む主Cと、GC等の5個のオブジェクトをリンクした。[Windows実比較CI](https://github.com/sh4869221b/niconico-desktop-v/actions/runs/48483985073/job/148938391013)

| ビルド | 初回の壁時計 | バイナリ |
| --- | ---: | ---: |
| 通常 | 62.018秒 | 2,454,949 B |
| `-nocache` | 31.139秒 | 1,458,311 B |

ビルドの壁時計は、それぞれ別の新規キャッシュへのツールチェーン導入後の1回。キャッシュのトレース出力を含む。

## Windowsでの反復結果

各値は同じ条件の2回の範囲。対は映像／AACの順。CPU時間は各生産ワーカー全体。

| GOP | 映像枠 | ビルド | 起動猶予 ms | 壁時計 秒 | PTS未準備 枚／AU | 最大消費遅れ ms | 1 ms超の消費遅れ 枚／AU | ピークWS MiB | CPU時間 秒 |
| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 2秒 | 8 | 通常 | 374–378 | 25.96–26.05 | 633–634 / 0 | 1788.7–1910.8 / 1.7–11.6 | 678 / 14–17 | 51.7 | 25.45–25.61 / 5.41–5.64 |
| 2秒 | 8 | `-nocache` | 303–304 | 24.30 | 0 / 0 | 6.9–14.7 / 14.1–15.8 | 5–20 / 8–38 | 50.4 | 14.33–14.70 / 3.70–3.75 |
| 2秒 | 12 | 通常 | 506–511 | 25.47–25.78 | 516–533 / 0 | 1054.8–1358.3 / 12.9–19.5 | 622–629 / 19–130 | 59.7–59.8 | 25.30–25.44 / 5.31–6.61 |
| 2秒 | 12 | `-nocache` | 397–401 | 24.40 | 0 / 0 | 6.9–13.7 / 12.8–15.5 | 3–13 / 14–20 | 58.4 | 14.19–14.70 / 3.75–3.88 |
| 4秒 | 8 | 通常 | 383–385 | 25.68–25.87 | 630–643 / 0 | 1379.0–1734.9 / 3.7–12.0 | 674–677 / 16–36 | 51.7 | 25.44–25.55 / 5.27–5.36 |
| 4秒 | 8 | `-nocache` | 303–308 | 24.30–24.31 | 0 / 0 | 2.4–12.2 / 10.8–11.2 | 4–12 / 22–80 | 50.4–58.4 | 14.44–14.45 / 4.02–4.31 |
| 4秒 | 12 | 通常 | 509–510 | 25.85–26.55 | 556–584 / 0 | 1537.2–2113.4 / 1.7–7.4 | 651–692 / 17–23 | 59.7–59.8 | 25.52–26.00 / 5.39–5.67 |
| 4秒 | 12 | `-nocache` | 398–415 | 24.40–24.42 | 0 / 0 | 0.7–12.8 / 1.6–14.3 | 0–17 / 21–25 | 58.4 | 14.42–15.17 / 3.56–3.59 |

8組の対応する試行では、`-nocache` のワーカーCPU時間は映像で41.6–43.9%（中央値43.3%）、AACで19.5–43.3%（中央値32.0%）減少した。通常版の8試行すべてで映像とAACのワーカーCPU時間の和が壁時計を超え、ゲストでの実行時間の重なりを確認できた。比較版では両ワーカーのCPU時間の和が壁時計を下回り、この集計から実行時間の重なりは定量化できない。

両レーンが全件PTSまでに準備できた試行は通常0/8、`-nocache` 8/8だった。全件の消費が1 ms以内だった試行は両方0/8。比較版で観測された消費の最大遅れは映像14.7 ms、AAC 15.8 msだった。対象はクラウドCIのヘッドレス診断であり、GUI・物理音声出力・NUCBOXでの挙動は未検証。

全16回の定時計測で、映像と音声のDTS/PTS・持続時間、出力順をFFprobeと照合した。別の4試行で両GOP・両ビルドの全720枚の可視画素がFFmpegと一致した。AACの1,153,024ステレオPCMフレームはビルド間でバイト一致、FFmpegとの差は最大1 LSBだった。共有索引処理のLinux回帰では720pの2秒GOPで全720枚の画素・時刻・表示順、4秒GOPでA/Vペーシングの画素・時刻・PCM、既存の索引境界を照合した。

Cloud作業環境から予備試行の結果アーティファクトを直接取得する補助コマンドはHTTP 403で拒否された。CI内の素材転送と公開ログからの測定値取得は成功した。

## 再現・移送

[Windows CIワークフロー](../../.github/workflows/v053-win-av-pacing.yml)と同様、まずFFmpeg 7.1.5を用意したDebian 13で下記の素材だけを生成する。Windowsへは素材ディレクトリをそのまま移す。Vの実行ファイルや参照ツールを素材に含める必要はない。

~~~sh
python3 -B tests/standard_vod/native_hd_soak.py /tmp/av-fixtures \
  --case 720-2s-motion --case 720-4s-motion
(cd /tmp/av-fixtures && sha256sum -c /path/to/repository/tests/standard_vod/pacing-fixtures-ffmpeg715.sha256)
~~~

Windows x64では公式V 0.5.3とMinGW GCCを使用し、独立照合用の `ffmpeg` と `ffprobe` をPATHに追加する。キャッシュと出力先は新規ディレクトリを使用する。

~~~powershell
$bench = Join-Path $env:TEMP ("nico-v053-paced-" + [guid]::NewGuid())
$cachedRoot = Join-Path $bench 'cached'
$nocacheRoot = Join-Path $bench 'nocache'
$cachedProbe = Join-Path $bench 'probe-cached.exe'
$nocacheProbe = Join-Path $bench 'probe-nocache.exe'
python -B tools/toolchain/development.py --root $cachedRoot setup
python -B tools/toolchain/development.py --root $nocacheRoot setup
python -B tools/toolchain/development.py --root $cachedRoot v -- -prod -arch amd64 -cc gcc -showcc -cflags '-fno-lto' -d hd_index_probe -o $cachedProbe tests/standard_vod/probe
python -B tools/toolchain/development.py --root $nocacheRoot v -- -prod -arch amd64 -cc gcc -showcc -cflags '-fno-lto' -d hd_index_probe -nocache -o $nocacheProbe tests/standard_vod/probe
python -B tests/standard_vod/native_windows_pacing.py $cachedProbe $nocacheProbe C:/temp/av-fixtures (Join-Path $bench 'results')
~~~

リンク引数に `media_*.o` が現れる通常版と、現れない `-nocache` 版を比較する。この違いが確認できない場合、同じ翻訳単位構成同士の結果として扱う。

このスクリプトは各試行のCSV・ログとGOP別JSONを保存する。ゲストから別コアを2つ確認できない場合や、affinity・タイマー・素材SHAを確認できない場合は測定を打ち切る。
