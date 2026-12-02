# ステレオ合成デモのプレイヤー操作

`--fixture` で起動して「合成 A/V デモ（48 kHz）」または「合成 A/V デモ（44.1 kHz）」を別窓で開く。両素材は約3秒で36枚の H.264 Baseline IDR を含み、デブロッキングを有効にしている。AAC-LC ステレオの合成音は、48 kHz が左440 Hz・右660 Hz、44.1 kHz が左554 Hz・右880 Hz。色と音の両方で素材を識別できる。「夜明けのピアノ」は従来の I_PCM 静止画と無音のテスト。

- **再生・一時停止**はボタンか動画面のクリックで切り替える。停止中は映像と時刻を保持する。
- **再生位置**は固定の合成素材内で指定できる。再生中に位置を指定すると新しい位置から再生し、一時停止中の操作では新しい位置を表示したまま停止する。
- **音量**は25ポイントずつ変更できる。ミュートは音量の設定値を保持する。音量ゼロやミュート中も映像は進む。
- **もう一度**は終了した素材を先頭から再生する。別の行を選ぶと同じプレイヤー窓で切り替わる。閉じたあとも一覧から再度開ける。

## 音声と時計

子プロセスの UI スレッドが単調時計、描画、音声出力を所有する。固定素材を開いたときは、分離と復号が終わってから再生を開始する。切り替えでは前の描画と音声を止め、世代番号で遅れて到着した復号結果を棄却する。

映像と音声は共通の PTS 原点で位置を決める。シーク、一時停止、音量変更、ミュートで Sokol の出力を停止する。再始動では現在位置からフレーム単位で L/R の交互 PCM を読み、現在のゲインで出力を組み直す。必要な場合は音声の開始 PTS まで無音を入れ、映像時計を再始動する前に PCM をキューに送る。ALSA 経路は終了時にデバイスへ送った分をドレインするため、可聴停止と出力開始の物理遅延は機器に依存する。

ランタイムは V、公式 `vlang/ui`、標準の `gg`／Sokol で構成する。分離、AVC/AAC 復号、時間管理と PCM のゲイン計算は V。音声ビルドは V 標準の `sokol.audio` を経由して Linux では ALSA の `libasound`、Windows では WASAPI とシステムの `ole32` に復号済み PCM を渡す。Linux の音声ビルドには `libasound2-dev` が必要。FFmpeg を使うのは合成素材生成とオフライン照合のときだけ。

## ビルドと試験

[V 0.5.2 と公式 UI の固定手順](native-ui.md#固定したツールチェーン)に従い、実行ファイルの隣に日本語 OTF フォントを置く。

```sh
mkdir -p build
v -d media_reference test modules/app modules/niconico modules/media
v -path "$PWD/modules|@vlib|@vmodules" -cc gcc cmd/niconico-desktop-v/player_test.v
v -path "$PWD/modules|@vlib|@vmodules" -d demo_audio -cc gcc \
  -o build/niconico-desktop-v cmd/niconico-desktop-v
./build/niconico-desktop-v --fixture

v -path "$PWD/modules|@vlib|@vmodules" -os windows -d demo_audio \
  -cc x86_64-w64-mingw32-gcc -cflags '-static' \
  -o build/NiconicoDesktopV.exe cmd/niconico-desktop-v
```

両周波数ともオフライン照合でデブロッキング済みの全36フレームが FFmpeg と全画素一致し、左右それぞれの PCM の最大誤差は1 LSBだった。プレイヤーの V テストは音量ゼロと復帰、途中位置からの L/R PCM、再開時のフレーム位置、停止中の時計を検査する。Windows 実機での出力、可聴停止・開始の遅延および一般配信の再生は未検証。

Linux の Xvfb では、ボタンと動画面の操作、停止位置の保持、前後シーク、再生完了後の再開、同じ窓での素材切り替えと閉窓後の再起動を確認した。仮想 ALSA の PCM を採取すると、一時停止・ミュート・音量 0% の各保持区間では非ゼロ値がなかった。75% から 50% に下げたときの振幅比は L が 0.662、R が 0.666 で、ゼロから戻したあとは再び両チャネルを検出した。44.1 kHz 素材の切り替え後に比較した129ブロックすべてで左右の新しい周波数がそれぞれ優勢だった。
