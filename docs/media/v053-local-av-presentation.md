# V 0.5.3 ローカル HLS の提示診断

基点は `83143bb140a52fe25a539ec9acc46043af42be3f`。Linux x86-64、AMD EPYC 9V74、V 0.5.3 `c53fad0`、GCC 14.2.0、FFmpeg 7.1.5。アプリには既存の `stream_trace`、`local_vod_ui_probe`、`local_vod_ci` を明示した。既定ビルドの設定はそのまま使い、診断の比較版にだけ `-nocache` を加えた。アプリ本体と上限に差分はない。

## 元の 720p/30 fps 素材が止まる段階

[Windows の A/V 診断](v053-win-av-pacing.md)で用いた24秒、720枚、2秒・4秒 GOP の素材を、[全ファイル SHA-256 一覧](../../tests/standard_vod/pacing-fixtures-ffmpeg715.sha256)で照合した。通常と `-nocache` の両アプリから、実際のローカル HLS 入力欄で同じマスターを開いた。

| 入力 | 両 GOP・両ビルドの結果 |
| --- | --- |
| 元のバイト列 | プレイリスト選択で停止。マスターが映像バリアントに加えて音声専用バリアントを掲載しており、ローカル経路の各1系統という条件に抵触。 |
| 別対照。マスターの音声専用バリアント告知だけを除外 | 初期化 MP4 で `unsupported MP4 box: edts`。映像・音声のプレイリスト、初期化 MP4、断片は元と同一バイト列。 |

どちらも断片要求と画像提示は0件。先の二条件を区別するため、元の素材を、制限付き編集リストに対応済みの独立プローブ `--soak-720p` と `--soak-720p-512` にも渡した。両制限で最初の映像断片 `lane-0-00.m4s` の読み込みに失敗し、復号0枚。先頭断片は2秒 GOP が763,756 B、4秒 GOP が1,528,344 B。索引診断の1 AU読込はこのアプリ経路から独立している。

## 別の 360p/30 fps で提示と音声コールバックを確認

コンテナ内の Xvfb とソフトウェア OpenGL を使い、ゲスト可視 CPU 2–4 の範囲で実行した。既存の通常ローカル HLS 経路に、上限内の合成640×360・48枚・1.6秒の別素材を通した。通常、`-nocache`、`-nocache`、通常の順。どちらのアプリも SHA-256 は `d2c34bd0c67a9a4382b2480c19b54cf5abbcabf7abd315e24c0fa51b54f29847`。観測値は同一バイナリの反復として扱う。

| 指標 | 4試行 |
| --- | --- |
| RGBAハッシュ・PTS・順序と描画コミット | 各48/48一致。各試行の提示用 RGBA をFFmpeg参照と照合 |
| 音声 | 各76,800ステレオPCMフレーム。FFmpegとの最大差1 LSB。途中の全ゼロコールバック0回、連続無音0 ms |
| 描画時点での音声カーソルからの PTS 遅れ | p95 19.53–23.93 ms、最大20.00–30.67 ms |
| ALSA 書き込みの最大間隔 | 試行別23.83–40.65 ms |
| キューの観測最大 | 各12映像枠、18,432–19,456 PCMフレーム |
| アプリのCPU時間・ピークRSS | 2.04–2.25秒、194.6–195.5 MiB |

実際のアプリの音声コールバックで埋めたバッファを、ペーシング付き ALSA 仮想デバイスの `snd_pcm_writei` と仮想デバイスの記録の双方で観測した。FFmpegの連続合成音声との比較で、開始・終了時のゼロを途中の無音から分けた。描画コミットは次の UI 描画コールバックで確認した。別の画面採取試行では X11 クライアント画面から識別マーカーを通常10枚、`-nocache` 12枚観測し、順序と対応するコミットを照合した。この採取試行のコミット数は47枚と48枚。採取とは別の予備試行でも2枚のスキップを記録した。合成360pでの物理走査・実音声出力・長時間の無欠落は未検証。

## 1080p/30 fps の独立索引診断

既存の24秒、各720枚の動きのある2秒・4秒 GOP を使用した。元 MP4 の全圧縮画像のSHA-256をHLSのものと照合した。連結した初期化 MP4 と映像断片の SHA-256 は2秒 GOP が `5dd291f85a774a333a303da7de79dd02fd14ac4e1d0ae7359db40eb5b31e7fd0`、4秒 GOP が `3bf471080a3421c7885c75e3610a39e53061b31c7401bea924ccfb0de1f04b66`。

`--paced-1080p` は既存の明示1080p・x264互換プロファイルを、1 AUずつ読むローカル索引診断に渡す。圧縮 AU の上限256 KiB、索引の上限、デコーダーのリソース制限は既存のもの。音声バッファ8 AU、映像8枠（2秒 GOP）または12枠（4秒 GOP）で、画素・PCMの枠合計は23.76 MiBまたは35.63 MiB。映像枠には復号中、並べ替え、提示待ちが含まれる。ゲストのトポロジー上で同一 NUMA の別々のコアである CPU 0 と1に AVC/AAC の各生産・消費ワーカーを割り当てた。音声も映像も PTS 期限で待機し、遅れたデータをそのまま順に消費した。OpenGL、ALSA、HTTP は通らない。

各組を通常→`-nocache`→`-nocache`→通常で直列に実行した。FFmpeg照合用のハッシュとPCMの書き出しは計時表から除いた。コンテナのビルドやGUI、単体テストには別のゲスト可視コアを使った。共有キャッシュやホスト全体の負荷は固定できない。以下の時間を物理CPUベンチマークや GUI の実時間再生の証拠には使えない。

| GOP・映像枠 | ビルド | 起動猶予 ms | 経過 秒 | AVC / AAC ワーカー CPU 秒 | 映像がPTSまでに ready / 720 | 映像の消費遅れ p95 / 最大 秒 | PCM がPTSまでに ready / 1,126 | ピークRSS MiB |
| --- | --- | ---: | ---: | --- | ---: | --- | ---: | ---: |
| 2秒・8 | 通常 | 560–696 | 54.07–55.08 | 52.91–53.24 / 15.59–16.03 | 10–11 | 28.12–29.15 / 29.42–30.57 | 1,121–1,126 | 107.0–107.1 |
| 2秒・8 | `-nocache` | 435–450 | 41.25–44.99 | 41.00–42.42 / 11.99–12.02 | 12–13 | 15.90–19.38 / 16.84–20.60 | 1,126 | 106.4 |
| 4秒・12 | 通常 | 859–935 | 52.49–54.62 | 51.88–53.50 / 15.60–15.94 | 18–19 | 26.32–28.09 / 27.68–29.73 | 1,126 | 129.3–131.0 |
| 4秒・12 | `-nocache` | 787–793 | 40.28–45.82 | 39.77–44.55 / 11.49–13.19 | 19–27 | 14.80–20.33 / 15.54–21.07 | 1,122–1,126 | 130.5 |

`-nocache` の実時間換算は15.7–17.9 fps。映像の読込・索引時間の累計は46–88 ms、映像枠への待ちは各試行1回。測定した待ち時間を差し引いた場合でも、先行画像の復号完了を待つため、最速の組で693/720枚が遅れる。音声の消費遅れは両ビルドの全試行で最大28.83 ms。1080p の主な制約は AVC 復号で、有限キューを増やす根拠は得られなかった。

計時を含む全12試行で各720枚の DTS・PTS・継続時間・表示順、1,126音声AUの時刻・順序がFFprobeと一致した。両 GOP・両ビルドの別照合計4試行で、各720枚の全可視YUV画素がFFmpegと同一。各1,153,024ステレオPCMフレームの最大差は1 LSB。

## 回帰

- 同じ720p・2秒 GOP を既存の `--paced-720p-audit` で再実行し、720枚の可視画素と時刻・表示順、1,126 PCM ブロックを照合した。PCMの最大差は1 LSB。
- 両版の既存360p分離VOD試験で各48枚と75音声AU、DTS/PTS、正の音声オフセット、断片境界での時刻不一致の拒否を確認した。
- Linux の参照付き V メディア単体試験は25/26ファイル合格。`avc_cabac_multiref_test.v:131` は現存しない `AvcDeblock.plane` を呼ぶためコンパイル不可。基点の別作業ツリーでも同じ失敗を再現した。
- 今回の差分について Windows CI、通常の HTTP 経路、720p/1080p のアプリ描画、実音声出力は未実行。

## 再現

Linux の Xvfb、xdotool、ソフトウェア OpenGL、ALSA・X11・GL の開発ヘッダー、FFmpeg/ffprobe 7.1.5、Python 3 と NumPy、GCC が必要。コンテナでは `debian:13` に既存 Linux CI の開発ヘッダーに加えて `libgl1-mesa-dri xvfb xdotool xauth xfonts-base fonts-dejavu-core python3-numpy` を入れ、ネットワークなしで GUI 試験を実行した。素材は [長尺診断](v053-hd-indexed-read.md) の4つの `*-motion` ケースを使う。

~~~sh
python -B tests/standard_vod/native_hd_soak.py /tmp/hd-fixtures \
  --case 720-2s-motion --case 720-4s-motion --case 1080-2s-motion --case 1080-4s-motion
for mode in normal nocache; do
  root="/tmp/v053-$mode"
  python -B tools/toolchain/development.py --root "$root" setup
  flag=()
  if [ "$mode" = nocache ]; then flag=(-nocache); fi
  python -B tools/toolchain/development.py --root "$root" build \
    --output "/tmp/$mode-app" -- -d stream_trace -d local_vod_ui_probe -d local_vod_ci "${flag[@]}"
  python -B tools/toolchain/development.py --root "$root" v -- -prod -arch amd64 -cc gcc \
    -cflags '-fno-lto' -d hd_index_probe "${flag[@]}" -o "/tmp/$mode-probe" tests/standard_vod/probe
done
python -B tests/standard_vod/local_presentation_ab.py --normal /tmp/normal-app \
  --nocache /tmp/nocache-app --font /usr/share/fonts/truetype/dejavu/DejaVuSans.ttf \
  --fixtures /tmp/hd-fixtures --output /tmp/local-av-presentation --observe-x11
~~~

1080p の例。出力ディレクトリは毎回新規とする。`--paced-1080p-audit` は映像ハッシュと PCM を別試行で保存する。4秒 GOP は入力を `1080-4s-motion` に替え、12映像枠を指定した。

~~~sh
case=/tmp/hd-fixtures/1080-2s-motion
taskset -c 0,1 /tmp/nocache-probe --paced-1080p "$case/hls" /tmp/1080-timed 8 0 1 >/tmp/1080-timed.log
taskset -c 0,1 /tmp/nocache-probe --paced-1080p-audit "$case/hls" /tmp/1080-audit 8 0 1 >/tmp/1080-audit.log
python -B tests/standard_vod/native_av_pacing.py "$case" --run /tmp/1080-timed --run /tmp/1080-audit
~~~
