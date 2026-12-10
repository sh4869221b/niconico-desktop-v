# ローカルfMP4の索引付き読み込み診断

固定対照は `09aab655a526f4fa3acae1b861ecd42255e0c7b2`。対象は前回512 KiBで先頭断片を拒否した、stock x264 medium / CRF 23の同じ合成HLS。720p・1080p、30 fps、2秒または4秒の固定GOP、各24秒・720枚。既存のHD寸法、線形編集、明示x264末尾互換を使用した。ランタイムのAU、断片、キューと復号の上限は従来の値を使う。診断の有効化フラグはLinux用の `-d hd_index_probe`。

## 索引と入力保持

- `styp → sidx → moof → mdat`、一つの独立映像トラック、32ビット箱サイズ、一つの最終 `mdat` に限定する。先頭の箱は外側の範囲だけを調べ、DTS/PTSは `tfdt`・`trun`と既存の線形編集処理から得る。
- 対象ファイルの論理長は32 MiB、`moof` バッファは16 KiB、索引は120 AU、1 AUは既存の256 KiB以内。既存デマルチプレクサと同じ `moof`・ランの検証を再利用し、予算内の全AUが順番に `mdat` 領域をちょうど埋めることを確認してから、1 AUずつ読む。提示の比較には断片ごとのフレームハッシュを並べ替える。入力ファイルを丸ごと保持する処理は参照用のPython側に限る。
- Linuxの固定ファイル記述子から `pread` で読み、読み込み前後と断片の報告前に、ファイル記述子とパスのデバイス・inode・サイズ・ナノ秒の変更時刻を照合する。再生用の並行世代管理ではなく、診断内の世代・断片・次AU番号を照合する。切り詰め、範囲外のランと読み込み、旧世代、同じAUの再要求、同サイズの上書き、パスの置換を拒否した。拒否時にAUの読み込み位置が進まないことを試験した。
- ファイル変更の検出はメタデータの照合による。書き込みを排除するスナップショット、既に復号した状態のロールバック、A/V同期・シーク・再試行は未検証。変更を検出した断片は結果を確定せず、診断プロセスを停止する。通常再生やHTTP範囲取得には接続していない。

断片ごとに保持する圧縮入力は索引作成時の `moof` と読み込み時のAUを別の段階で確保する。数値は読み込み側のバッファ長で、VのGC、内部コピー、デコーダーの映像面やRSSは含めない。

## FFmpegとの照合

各720枚の全可視画素と表示順、復号順のDTS/PTSをFFmpeg/FFprobeと比較した。前回の全断片読み込みでは4素材とも先頭で停止した。索引付き読み込みの結果を以下に示す。

| 素材 | 画素・時刻一致 | 最大moof B | 最大AU読込 B |
| --- | ---: | ---: | ---: |
| 720p・2秒 | 720 / 720 | 584 | 32,015 |
| 720p・4秒 | 720 / 720 | 1,064 | 30,873 |
| 1080p・2秒 | 720 / 720 | 584 | 56,342 |
| 1080p・4秒 | 720 / 720 | 1,064 | 54,146 |

音声は読まず、PCMとA/V通し再生はこの診断の対象外。既存の線形編集・VOD・ストリーム・シークのLinux V単体試験17件が通過した。従来の断片読込による短いHDの通し・シーク、512 KiB境界、音声上限も回帰確認した。Windows x64の交差リンクは診断フラグなし・`-gc none`の既存プローブで確認した。Windowsのネイティブ実行とLinux専用の索引読み込みは今回のWindows CIには載せていない。

## 現行V 0.5.3での復号時間

Linux x86-64、AMD EPYC 9V74、GCC 14.2.0、V 0.5.3 `c53fad0`、`-prod -cc gcc -cflags '-fno-lto'`、既定GC。同一ソース・同一1080p/2秒GOPの先頭90枚、論理CPU 0で比較した。ビルドキャッシュは分離し、各版で先に30枚をウォームアップした。3組を交互に直列試行した。AVC計時には読み込み・索引検証・画素ハッシュを含めない。入出力以外の復号処理を細分化する計測は今回行っていない。

| ビルド | 90枚のAVC復号時間・3試行 | 中央値 | 中央値換算 |
| --- | --- | ---: | ---: |
| 既定 | 9.776、10.727、10.370秒 | 10.370秒 | 8.68 fps |
| `-nocache` | 4.650、4.612、4.877秒 | 4.650秒 | 19.35 fps |

索引とAU読み込みの累計は既定で4.61〜9.58 ms、`-nocache` で4.97〜5.15 ms。前回と同じ方向のビルド差を、現行V 0.5.3で観測した。差は読み込み時間では説明できず、この条件では両版とも30 fpsに届かない。`-nocache` 版でも1080p・2秒の全720枚を別途FFmpegと照合した。既定ビルド設定の変更や復号最適化は行っていない。

## 再現

```sh
python -B tools/toolchain/development.py setup
python -B tools/toolchain/development.py v -- -prod -arch amd64 -cc gcc -cflags '-fno-lto' -d hd_index_probe -o /tmp/hd-index tests/standard_vod/probe
python -B tests/standard_vod/native_hd_soak.py /tmp/hd-fixtures --case 720-2s-motion --case 720-4s-motion --case 1080-2s-motion --case 1080-4s-motion
python -B tests/standard_vod/native_hd_indexed.py /tmp/hd-index /tmp/hd-fixtures/1080-4s-motion /tmp/hd-index-reference --cpu 0
/tmp/hd-index --indexed-checks /tmp/hd-fixtures/720-2s-motion/hls /tmp/hd-index-boundaries
taskset -c 0 /tmp/hd-index --indexed-1080p /tmp/hd-fixtures/1080-2s-motion/hls /tmp/hd-index-bench 90
```

各出力先は新しいディレクトリを指定する。比較版は別のツールチェーンキャッシュで同じオプションに `-nocache` を加えてビルドする。テスト素材の生成にはFFmpeg 7.1.5を使った。
