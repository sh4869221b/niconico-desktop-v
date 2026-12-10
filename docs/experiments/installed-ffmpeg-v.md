# インストール済み FFmpeg の再生境界

基点は vlang/gui 配信再生の `6d0ea7a1f43bde54663b5a2a7aab27b62002c98d`。アプリの既定は Media Foundation。今回は FFmpeg の子プロセス、HLS 中継、A/V 時刻と世代を検証する独立したプローブを用意した。アプリの GUI、設定保存、WebView2 の認証とセッションはこのプローブに接続していない。

## 接続点

- `playback.installed_ffmpeg` に選択済みのローカル絶対パスを渡す。同じフォルダーの `ffprobe` とバージョン・ビルド設定が揃うことを確認する。パス未指定・ペア欠落・起動不可は呼び出し側に返す。PATH の自動探索、導入、同梱、自動切替はしない。
- 視聴コントローラーが通常の権限取得後に `WatchClient.ffmpeg_relay` を選ぶ。従来の上限付き中継を使い、平文 VOD で必要な URI だけをローカルへ書き換える。CLI の許可プロトコルは HTTP/TCP。FFmpeg 標準の拡張子検査を維持する。認証ヘッダー・Cookie・署名付き上流 URL はアプリ内の中継に留まる。
- `FFmpegPlayback` は `request_window`／`change_quality` と世代付きの `poll` を提供する。画質変更には呼び出し側の位置を渡し、停止状態を保持する。新要求の前に前の子プロセスを終了・回収する。PCM と RGBA はプロセス間でメモリ保持し、索引用の FFprobe に一度だけランダムなループバック経路で渡す。
- 現行 vlang/gui の親プロセスが中継を作り、プレイヤー子プロセスにはローカル経路だけを渡す。`gui_stream_d_gui_player.v` の `gui_open_watch_session` で MF の `playback.Session` を開く。FFmpeg を接続するには、この IPC 境界でバックエンド選択を動画単位に固定して中継の用途を伝え、音声デバイスの消費クロックと提示キューを持つ FFmpeg 向け `Session` が必要。選択の保存、実動作ラベル、失敗表示はこの接続と一緒に検証する。

## 検証範囲

FFmpeg 7.1.5 の VFR 合成 fMP4 HLS を、既存中継の模擬上流で処理した。映像 `.cmfv`、音声 `.cmfa` は別ストリーム。2素材で各64枚の RGBA・PTS・順序、191,488／179,200音声サンプルのハッシュと時刻を別の全編 FFmpeg 出力に照合した。信号を250 ms遅らせた対照では音声トラックの PTS は0 ms、信号検出は271.375 ms。入力トラックを250 msずらした対照では、AAC化した基準の先頭音声 PTS が228.000 ms、信号検出が249.374 msで、プローブは参照と1サンプル以内で一致した。この値はデバイスの A/V 同期を測ったものではない。

1.980秒から2秒境界を越えるシークで8枚が参照と一致。停止状態で画質を変え、同じ位置・停止状態、別画質の8枚、旧世代の不受理を確認した。末尾4秒では最後のフレームと音声の境界を確認した。応答待ちの子の取消、ffmpeg 不在、ffprobe 不在、互換性のない実行ファイルも試験した。

出力は640×360 RGBA、48 kHzステレオの半秒窓。1窓の受信データは32 MiBまで。短い VOD 専用で、先頭からのプリロールを8秒以内に制限している。HLS の公称尺が VFR 素材の最終フレームを覆わない場合があったため、短尺の範囲でパケット時刻により末尾を求める。共通の起点も両トラックの最小 PTS から求め、音声側の HLS 開始表示で先行する映像を落とさないようにした。FFmpeg 7.1.5 の入力側 `-ss` を別の B フレーム入り fMP4 対照で試したところ、境界付近で全編参照と枚数が揃わなかったため採用していない。長尺・実配信に適用する前に、セグメント基準のシークを独立した全編参照で検証する必要がある。

Windows にはバイナリパイプを読み、OS ハンドルを回収する専用ランナーを用意した。X64 CI は既存の検証用 FFmpeg 配布を一時利用する。GPU 復号やゼロコピー、実画面、WASAPI 出力、長尺性能は本検証の対象外。

## 再現

V 0.5.3 の固定ツールチェーンと、既に利用できる同じ配布の ffmpeg・ffprobe が必要。

```sh
python -B tools/toolchain/development.py v -- -cc gcc test modules/playback modules/niconico
python -B tools/toolchain/development.py v -- -cc gcc -d watch_ui_probe -o /tmp/v-ffmpeg-probe tests/ffmpeg_backend/probe.v
python -B tests/ffmpeg_backend/fixture.py /tmp/v-ffmpeg-probe /usr/bin/ffmpeg /tmp/v-ffmpeg-fixture
```
