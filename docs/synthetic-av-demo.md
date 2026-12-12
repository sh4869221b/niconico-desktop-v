# 合成 fMP4 HLS の動画と音声

このページは初回のモノラル版の記録。現行の素材と操作は [ステレオ合成デモ](player-controls-stereo.md) を参照。

`--fixture` で起動し、一覧から「合成 A/V デモ（48 kHz）」または「合成 A/V デモ（44.1 kHz）」を選んでプレイヤーを開く。図形が約3秒動き、表示フレーム番号は36で止まる。再生窓を開いた状態で一覧の別の行を選ぶと、同じ窓で切り替わる。「夜明けのピアノ」は16×16の I_PCM 静止画と AAC 無音を扱う従来のテスト。一般動画は再生未対応と表示する。

同梱素材は、数式で作った64×48の Y′CbCr 4:2:0 と二つの正弦波を符号化したもの。H.264 は Baseline、12 fps、全フレーム IDR、単一スライス、デブロッキング無効とした。音声は非ゼロの AAC-LC モノラルで、生成時に PNS と TNS を無効化した。各版の HLS は初期化セグメント一つと fMP4 メディアセグメント三つを含む。[素材と生成スクリプト](../cmd/niconico-desktop-v/fixtures)

## 時間と出力

プレイヤーのワーカーが同梱 HLS を分離し、純 V で各フレームを復号する。AAC の重畳は連続するセグメントをまたいで保持し、コンテナの継続時間に従って終端のパディングを除く。動画と音声の元の PTS をそれぞれの timescale から共通原点へ換算する。描画時は、単調時計の経過時間に到達した最新の PTS の画像を選ぶ。選択が変わると旧 PCM を停止し、古い復号結果は世代番号で棄却する。

描画は公式 `vlang/ui` と V 標準の `gg` が担う。既定ビルドは PCM まで検証する。V のビルドに `-d demo_audio` を付けると、V 標準の `sokol.audio` が復号済み PCM を Linux の ALSA または Windows の WASAPI に渡す。出力レートやデバイスを確認できないときも映像は進む。音声を有効にした場合、Linux の開発環境には `libasound2-dev` を用意する。実デバイスの遅延補正と可聴出力の確認は今後の作業。

## 再現

[V 0.5.2 と公式 UI の固定手順](native-ui.md#固定したツールチェーン)に従い、出力先に日本語 OTF フォントを置く。リポジトリルートから実行する。

```sh
mkdir -p build
v -d media_reference test modules/app modules/niconico modules/media
v -path "$PWD/modules|@vlib|@vmodules" -cc gcc cmd/niconico-desktop-v/player_test.v
v -path "$PWD/modules|@vlib|@vmodules" -cc gcc -o build/niconico-desktop-v cmd/niconico-desktop-v
./build/niconico-desktop-v --fixture

v -path "$PWD/modules|@vlib|@vmodules" -os windows -d demo_audio \
  -cc x86_64-w64-mingw32-gcc -cflags '-static' \
  -o build/NiconicoDesktopV.exe cmd/niconico-desktop-v
```

`media_reference` のテストと合成素材の再生成には FFmpeg を使う。素材だけを再生成する場合は、別ディレクトリを指定できる。

```sh
python3 cmd/niconico-desktop-v/fixtures/generate.py "$(mktemp -d)"
```

## 確認結果

- FFmpeg 7.1.5 とのオフライン照合で、両周波数とも36フレームの Y・Cb・Cr が全画素一致した。トリム前の PCM は 44.1 kHz で134,144、48 kHz で145,408サンプル。全サンプルの最大絶対誤差は両方とも1 LSBだった。
- V のテストで、44.1 kHz の端数を累積させない換算、動画と音声の PTS のずれを考慮した表示開始、および両素材の映像・音声終端が動画の timescale の1 tick 未満でそろうことを確認した。
- Linux の Xvfb で、時刻とフレーム番号が進み、図形の位置が変わり、両版が36フレームで終了することを確認した。ひとつの再生窓で 48 kHz、44.1 kHz、静止画を切り替え、再生窓を閉じても一覧は残った。音声ビルドでは ALSA の仮想出力に非ゼロ PCM が到達した。
- 音声を有効にした Windows x64 向けのクロスビルドに成功した。Windows 実機の再生・WASAPI・日本語 IME は未検証。一般配信には P/B ピクチャ、デブロッキング、AAC ステレオなどの対応が残る。
