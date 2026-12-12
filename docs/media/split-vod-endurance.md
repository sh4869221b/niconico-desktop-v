# 分離fMP4 VODの32秒検証

分離VODの公式V UIを、通常の25 fpsと30 fpsの時刻を持つ合成素材で検証する。各レートとも640×360、正確に32秒。映像は検証済みの `fourref/48000` から先頭の32枚の閉じたI/P GOPを取り出し、AVCのアクセスユニットをそのまま繰り返す。30 fps版は元の時間尺度を使う。25 fps版はMP4のトラック時刻だけを変更し、元のAVCビットストリームの公称30 fps情報を保持する。

| レート | 映像フレーム | 映像断片 | 音声断片 | ステレオPCMフレーム |
|---|---:|---:|---:|---:|
| 25 fps | 800 | 25 | 34 | 1,536,000 |
| 30 fps | 960 | 30 | 34 | 1,536,000 |

映像はIDRで始まる32枚を1断片とする。48 kHz AAC-LCは合成音を1回の連続エンコードで作り、先頭1,500 AUを45 AUずつと末尾15 AUに分割する。AACの初期プライミングを含み、追加のドレインAUを除く。両プレイリストは別々の断片境界とシーケンスを持つ。デマルチプレクスと復号は純V。断片数40、HTTP応答256 KiB、提示画像12枚、PCM 230,400フレームの上限内で実行する。

## 再現方法

[分離VODの短い検証](split-vod-gui.md)と同じV 0.5.2、公式 `vlang/ui` の `2f6fd14e67cf3da8cae1dff162493b762ffc8289`、Xvfb、仮想ALSA、FFmpeg・ffprobe、Python 3とNumPyを使う。GUIの試験は順に実行する。

```sh
work=$(mktemp -d)
vpath="$PWD/modules|@vlib|@vmodules"
v -prod -cc gcc -cflags '-fno-lto' -d demo_audio -d stream_trace -d split_endurance_trace \
  -d builtin_writeln_should_write_at_once -path "$vpath" -o "$work/player" cmd/niconico-desktop-v
taskset -c 0-3 python3 -B tests/standard_vod/endurance.py --player "$work/player" \
  --font /path/to/japanese-font.otf --output "$work/runs"
```

各レートで通常2回、映像の中間断片を650 ms遅延する対照、音声の中間断片を650 ms遅延する対照を実行する。`--fps 30` などで計測レートを限定できる。素材生成のみの場合は `python3 -B tests/standard_vod/endurance_fixture.py --fps 30 /path/to/new-directory` を使う。

仮想ALSAへ渡った全3,072,000 PCM成分は、FFmpegの独立したs16参照と照合する。コールバックの既定ゲインを逆算し、整数PCMの格子から外れた値と1 LSBを超える差を試験エラーにする。挿入無音とEOF後の無音は別に数える。画像はFFmpegの提示PTSとYUVから求めたRGBAハッシュで照合し、期限を超えたPTSを別に記録する。断片の順序、再生完了時のPCM消費位置、EOFと出力の前後関係も検査する。

CPU時間はプレイヤープロセスのユーザー・システム時間の合計。定常時のRSS、準備済み画像キュー、PCMリング残量はソース消費位置20～80%で約100 msごとに採取する。最大値はプレイヤーのRSS高水位と、内部保留や未書き込みPCMも含む既存診断の各予算値。FFmpeg、Xvfb、HTTPサーバー、PythonのメモリはプレイヤーRSSから除外する。結果は各試行の `result.json` と `sampled.json` に出力する。
