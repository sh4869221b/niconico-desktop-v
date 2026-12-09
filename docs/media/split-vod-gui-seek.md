# 分離fMP4 VODの固定点シーク

`--split-vod-player PORT --seek-fixture` は、同じ公式V UIの合成素材専用モード。既存の `--split-vod-player PORT` と別に指定する。IPv4ループバックの既知のマスター、プレイリスト、初期化マップをSHA-256で照合してから固定点を受け付ける。各世代で取得する映像・音声断片も同じ方法で検証し、不一致はその世代のエラーとして表示する。シーケンス番号やEXTINF、同期フラグから候補を推測する機能は持たない。

| 選択 | 48 kHzソース再開位置 | 最初の映像 | 最初のAAC AUから残すフレーム |
|---|---:|---:|---:|
| IDR 0.800 秒 | 156,800 | 156,800 | 512 |
| B 0.833 秒 | 158,400 | 158,400 | 960 |
| AAC 境界直前 1.067 秒 | 169,599 | 169,600 | 1 |

映像はいずれも2番目の断片の実際のIDRから新しく復号し、対象より前の画像を捨てる。音声は同じ候補断片内の先行AUからオーバーラップを復元する。AAC境界ではソースの1フレームを再生し、次の断片の音声に連続させる。先行AUが候補の直前の断片にある場合、任意位置、PNS、編集リストによるトリムは未対応。メディアAPIの由来と独立試験は [限定シーク](split-vod-seek.md) を参照。

画面は選択した位置と現在の再生位置を別々に表示する。停止中の選択は新世代を準備し、再生を押すまで音声が進まない。再生・バッファリング中に選択すると、新世代の準備後に再生する。操作時は旧要求を無効化し、既存音声バックエンドを停止・結合してワーカーを回収する。新世代は独立したリングとデコーダーを使い、選択したソース時刻と新リングの読出し数から時計を作る。

## 再現

[分離VODの検証](split-vod-gui.md)と同じV 0.5.2、公式 `vlang/ui` の `2f6fd14e67cf3da8cae1dff162493b762ffc8289`、GL、Xvfb、xdotool、仮想ALSA、FFmpeg・ffprobe、Python 3とNumPyを使う。

```sh
work=$(mktemp -d)
vpath="$PWD/modules|@vlib|@vmodules"
v -prod -cc gcc -cflags '-fno-lto' -d demo_audio -d stream_trace \
  -d builtin_writeln_should_write_at_once -path "$vpath" -o "$work/player" cmd/niconico-desktop-v
taskset -c 0-3 python3 -B tests/standard_vod/gui_seek.py --player "$work/player" \
  --font /path/to/japanese-font.otf --output "$work/seek"
```

GUIのIDR・B・AAC固定点、同じURIの遅延中の切替と同じ位置の再選択、破損素材を拒否した後の選び直しを試す。表示PTSとRGBAをFFmpeg参照に照合し、仮想ALSAの書き込みを音声バックエンドの停止完了で世代別に分けて、各世代が実際に提出した全PCMをその位置からの独立参照と比較する。中断時に仮想ALSAへまだ渡っていないコールバックの1ブロック分は別に記録し、EOFの世代は全サンプルの提出を要求する。出力は各試行の `result.json` に保存する。Windows CIは媒体の境界・状態再構築・古い要求拒否と、公式UIを含むx64ビルドを非対話で検査する。
