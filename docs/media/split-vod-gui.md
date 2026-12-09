# 分離 fMP4 VOD の実時間検証画面

`--split-vod-player PORT` は、公式V UIに接続した専用の検証画面を起動する。接続先は `127.0.0.1` の指定ポートで、固定のマスターと、英数字・ハイフン・アンダースコアからなる同一ルートの素材名を使う。クリアな合成素材向け。既存の `--loopback-player` と同じHTTPサイズ制限を使う。

逐次復号ワーカーは各トラックの圧縮断片を一つずつ保持する。12枚の提示予算は、並べ替え中の画像、ワーカーから渡した画像、UIがアップロード中の画像の合計。AVC内部DPBは従来の参照上限を適用する。音声には既存の230,400フレームのリングを使い、リングと未書き込みのAAC出力を合わせて容量内に制限する。未着断片の手前で、映像の連続区間までに収まるPCMだけを渡し、AACが境界をまたぐときは残りを保持する。

48 kHzステレオのコールバックが読み出したサンプル数に共通のソース時刻原点を足し、映像の提示時刻を決める。音声デバイスが開けない場合はエラーを表示する。一時的な入力不足でコールバックが無音を出しても、ソースの再生位置は進まない。ハッシュ記録はUIがテクスチャをアップロードした時点で採取する。期限切れの画像は描き直さず、欠落したPTSを別に記録する。

25/30 fpsの360p映像と48 kHzステレオの組み合わせで、各トラックの時刻が48 kHzのサンプル境界に正確に乗る範囲を扱う。音の開始が遅い場合の先頭無音と先に音が終わる場合の末尾無音は、トラックの時刻から決まる。映像の外側では画像を表示しない。開始差の上限は1秒。編集リストによる先頭・末尾トリム、任意位置へのシーク、実サービスの動画取得は対象外。画面にトリム・シーク未対応を表示する。

## Linuxでの再現

V 0.5.2と公式 `vlang/ui` の `2f6fd14e67cf3da8cae1dff162493b762ffc8289` を使う。Xvfb、xdotool、仮想ALSA、GCC、日本語フォント、FFmpeg・ffprobe、Python 3とNumPyが必要。準備は [従来のループバック検証](incremental-loopback.md#reproduce-on-linux) を参照。

```sh
work=$(mktemp -d)
vpath="$PWD/modules|@vlib|@vmodules"
v -prod -cc gcc -cflags '-fno-lto' -d demo_audio -d stream_trace -d stream_perf \
  -d builtin_writeln_should_write_at_once -path "$vpath" -o "$work/player" cmd/niconico-desktop-v
v -prod -cc gcc -path "$vpath" -o "$work/probe" tests/standard_vod/probe
python3 -B tests/standard_vod/gui_smoke.py --player "$work/player" --probe "$work/probe" \
  --font /path/to/japanese-font.otf --output "$work/split"
```

1.6秒の素材で通常、音声断片の650 ms遅延、映像断片の650 ms遅延、映像断片を半分で切断、音声開始を1,024サンプル遅らせる対照を実行する。長い対照は同じ8枚の合成GOPを使い、映像80枚と連続したAAC 125 AUを別々の境界で再梱包する。すべてのフレームのPTSとRGBA参照を作成し、画面に渡った画像または期限切れとして記録された画像と照合する。`--require-complete-images` で表示抜けも試験エラーにできる。

仮想ALSAへ渡ったF32 PCMを連続した純V出力とバイト比較し、オフラインのFFmpeg参照とも全s16成分を照合する。PCMを進めない無音、意図したトラック間の先頭無音、出力先の起動・終了時の無音を区別する。A/V差は照合済みの仮想ALSA書き込み時刻と画像のアップロード時刻から算出する。物理スピーカーや画面の出力遅延は含まれない。切断時は検証済みのPCMまでを出し、未着側の内容を生成して再生を続けることはない。

Windowsのジョブは同じSHAでヘッドレス素材、PCM境界と旧キューの非対話回帰、公式UIのWindows x64ビルドを検証する。
