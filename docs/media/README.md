# HLS と純 V メディアコア

`modules/media` は、許可を得て取得済みの非暗号化 HLS と fMP4 のバイト列を受け取り、コンテナから圧縮サンプルを取り出します。対応するサンプルは純 V で Y′CbCr 4:2:0 の平面または符号付き 16 ビット PCM に復号します。最初の対象は Windows デスクトップの再生経路で、現時点で検証済みの素材は合成ベクトルです。

## 対応範囲とコンポーネント境界

| API | 対応範囲 |
| --- | --- |
| `parse_playlist` | UTF-8 のマスター／メディアプレイリスト、画質候補、代替音声の参照、`EXT-X-MAP`、メディアシーケンス、discontinuity の境界と番号。URI は受信時の文字列を保持する。 |
| `parse_init`、`demux_fragment` | 自己完結した初期化セグメントと、`default-base-is-moof` を使うフラグメント。`avc1`、`mp4a`、`trex`／`tfhd`／`trun` の既定値と上書き、`tfdt`、複数のランとトラック。 |
| `decode_avc` | H.264 Baseline、8 ビット 4:2:0、プログレッシブ、デブロッキングの有効・無効。SPS/PPS 各1個と、単一 IDR スライス。I_PCM は最大 1920×1088。圧縮 Intra_4x4 と I_16x16 の対応範囲は [AVC 復号の詳細](h264-intra.md) を参照。 |
| `new_avc_decoder`、`AvcDecoder.decode` | 限定 Baseline I/P は1参照。最大40×23マクロブロックの High CABAC I4/I8/I16/P は最大4参照で、前後2参照を使う限定的な非参照 B も扱う。640×360 の表示クロップを照合済み。High の圧縮 I/P は輝度・色差残差、可変 QP、デブロッキングに対応。単一マクロブロックの I_PCM はフィルタ無効時に受理。 [Baseline の範囲](h264-inter.md)・[High CABAC の範囲](h264-cabac.md)・[非参照 B の範囲](h264-cabac-b.md) |
| `decode_aac` | AAC-LC モノラル、1024 サンプルのロングウィンドウ、単一チャネル要素、スペクトル帯域ゼロ。受理したフレームの逆変換と重畳はすべてゼロになり、無音 PCM を出力する。 |

DTS は `tfdt` から各サンプルの duration を積算し、PTS は DTS に composition offset を加算します。オフセットは `trun` v0 では符号なし、v1 では符号付きです。値はトラック固有の整数 tick と timescale で返します。呼び出し側は再生時計へ変換し、discontinuity で状態を切り替えます。サンプルのデータは入力フラグメントを参照するため、利用中の入力とサンプルを読み取り専用として扱います。

取得側が URI の解決、スキーム・オリジンの確認、認可済みのリクエスト、帯域選択、再試行を担当します。このモジュールはファイルやネットワークを開きません。HLS の `METHOD=NONE` 以外のキー指定とセッションキー、対応範囲外の MP4 保護情報や外部データ参照を拒否します。バイト範囲、LL-HLS のパーツ・差分、MP4 の edit list、TS、汎用 MP4、AVC と AAC は上表のビットストリームを受理します。

パーサーは HLS を 1 MiB、行を 8 KiB、種類ごとの項目数を 4096、MP4 初期化データを 4 MiB、フラグメントを 32 MiB に制限します。MP4 の同階層ボックスは 4096、トラック数は 32、フラグメント入力あたりのサンプルは 16384 が上限です。サンプルの `mdat` 範囲、ランの重複、トラックとサンプルの対応、時刻のオーバーフローも検査します。

## 依存関係と出典

実行時のメディア処理には V と V 標準ライブラリを使います。追加のメディア依存を導入する場合は V 製とし、取り込むソースの URL、固定リビジョン、ライセンス、必要な帰属を記録します。本実装は公開仕様から記述しており、MyGo、Zig、既存デコーダのソースは取り込んでいません。MyGo 版は再生機能の比較にのみ参照しました。

UI は [公式 vlang/ui](https://github.com/vlang/ui) とその標準描画境界を想定しています。Windows 側の描画 API には復号済みの映像、音声出力 API には復号済みの PCM を渡す設計です。V のビルド用 C ツールチェーン、UI の描画基盤、Windows への音声出力はコーデック実装と区別します。FFmpeg、libmpv、LibVLC、OS 提供デコーダ、WebView を実行時のデマルチプレクスや復号に使いません。FFmpeg は任意のオフライン照合テストでだけ起動します。AVC／AAC の配布時の特許ライセンスは、ソースの出典とは別に確認が必要です。

- プレイリストと fMP4 セグメントの制約。 [RFC 8216](https://www.rfc-editor.org/rfc/rfc8216.html)・[W3C ISO BMFF Byte Stream Format](https://www.w3.org/TR/mse-byte-stream-format-isobmff/)
- ボックス、サンプル記述、AVC 設定レコード。 [ISO/IEC 14496-12](https://www.iso.org/standard/83102.html)・[ISO/IEC 14496-15](https://www.iso.org/standard/89118.html)
- AVC の SPS/PPS、スライス、I_PCM と AAC の AudioSpecificConfig、AAC-LC の要素構造。 [ITU-T H.264](https://www.itu.int/rec/T-REC-H.264)・[ISO/IEC 14496-3](https://www.iso.org/standard/76383.html)

## 再現手順

リポジトリルートで実行します。標準テストは V 0.5.1 だけで実行できます。

```sh
v fmt -verify modules/media
v test modules/media
```

Linux で FFmpeg 7.1.5 を PATH に置くと、合成した `H.264`／AAC の独立した復号と HLS への再多重化も照合できます。テストが一時ディレクトリ内に素材を生成し、終了時に削除します。

```sh
v -d media_reference test modules/media
```

| 合成ベクトル | 照合する出力 |
| --- | --- |
| 16×16 H.264 Baseline IDR、I_PCM 1マクロブロック。Y の先頭に `00 00 01`、Cb と Cr に別々の定数を入れる。 | Y、Cb、Cr を順に連結した 384 バイト。SHA-256 `4cdc12d6bf6d2996d2f3b30d12a52e385c763950be35a39ae8cb0b82aff61667`。 |
| 48 kHz AAC-LC モノラル、ASC `1188`、アクセスユニット `00c80007`。 | 1024 個のゼロの符号付き 16 ビット PCM。リトルエンディアンで SHA-256 `e5a00aa9991ac8a5ee3109844d84a55583bd20572ad3ffcd42792f3c36b183ad`。 |

圧縮 AVC の独立照合ベクトルについては [AVC 復号の詳細](h264-intra.md) を参照してください。標準テストでは、さらに 32×32 の I_PCM マクロブロック配置、PTS が負になる符号付きオフセット、複数トラックとラン、入力の途中切断、サイズ・サンプル数の上限、保護情報や対応外ビット列の拒否を検査します。

## 一般動画の再生に残る作業

- High CABAC では640×360の未加工合成動画12画面と全スキップP、符号化参照を画素単位で照合済み。P内のI4/I8/I16とインター8×8変換を扱います。小型の別系列で16×8・8×16・`P_8x8` の4種類のサブ分割を照合済み。 [High CABAC の試験](h264-cabac.md)・[限定 B の照合と表示順の残作業](h264-cabac-b.md)
- AAC は非ゼロ音源のコードブック、逆量子化、IMDCT とウィンドウ重畳、短窓、ステレオと必要な符号化ツールを実装し、連続フレームの PCM、サンプル数、チャンネル順を検証する。
- 許諾済みの素材から、必要なコンテナ機能とタイムラインの条件を確定する。別プレイリスト音声との同期、シーク、停止と再開、Windows での映像・音声出力を統合して実機で確かめる。
