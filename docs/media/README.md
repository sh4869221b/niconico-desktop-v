# HLS と純 V メディアコア

`modules/media` は、許可を得て取得済みの非暗号化 HLS と fMP4 のバイト列を受け取り、コンテナから圧縮サンプルを取り出します。対応するサンプルは純 V で Y′CbCr 4:2:0 の平面または符号付き 16 ビット PCM に復号します。最初の対象は Windows デスクトップの再生経路で、現時点で検証済みの素材は合成ベクトルです。

## 対応範囲とコンポーネント境界

| API | 対応範囲 |
| --- | --- |
| `parse_playlist` | UTF-8 のマスター／メディアプレイリスト、画質候補、代替音声の参照、`EXT-X-MAP`、メディアシーケンス、discontinuity の境界と番号。URI は受信時の文字列を保持する。 |
| `parse_init`、`demux_fragment` | 自己完結した初期化セグメントと、`default-base-is-moof` を使うフラグメント。`avc1`、`mp4a`、`trex`／`tfhd`／`trun` の既定値と上書き、`tfdt`、複数のランとトラック。 |
| `decode_avc` | H.264 Baseline、8 ビット 4:2:0、プログレッシブ、デブロッキングの有効・無効。SPS/PPS 各1個と、単一 IDR スライス。I_PCM は最大 1920×1088。圧縮 Intra_4x4 と I_16x16 の対応範囲は [AVC 復号の詳細](h264-intra.md) を参照。 |
| `decode_aac`、`new_aac_decoder`、`AacDecoder.decode` | AAC-LC モノラル（SCE）／ステレオ（CPE）、44.1 / 48 kHz、1 チャネルあたり 1024 サンプル。長窓・開始窓・短窓・停止窓、正弦・KBD 窓、スペクトル符号表 1〜11。ステレオは共通窓と独立窓、帯域別 M/S を扱う。 |

DTS は `tfdt` から各サンプルの duration を積算し、PTS は DTS に composition offset を加算します。オフセットは `trun` v0 では符号なし、v1 では符号付きです。値はトラック固有の整数 tick と timescale で返します。呼び出し側は再生時計へ変換し、discontinuity で状態を切り替えます。サンプルのデータは入力フラグメントを参照するため、利用中の入力とサンプルを読み取り専用として扱います。

連続音声はトラックごとに `new_aac_decoder(track)` でデコーダーを作り、`AacDecoder.decode(sample)` に復号順で渡します。各呼び出しで `channels * 1024` 個の符号付き 16 ビット PCM と入力の PTS・timescale を返します。ステレオの `pcm` は L、R の順に交互に並びます。左右それぞれが前の窓形状と窓付き IMDCT の末尾を保持するため、スペクトル帯域ゼロのフレームにも直前の音が残ることがあります。破損・対応外のフレームを拒否した場合は両チャネルの状態を保持します。シークや discontinuity には `reset()`、トラック設定の切り替えには新しいデコーダーを使います。`decode_aac(track, sample)` は初期重畳ゼロでの単一フレーム復号です。

44.1 / 48 kHz では長窓 49 帯域、短窓 14 帯域、短窓のグルーピング、`ZERO_HCB`、スケールファクタ差分、HCB11 のエスケープ値を扱います。共通窓の CPE は `ms_mask_present` の 0（L/R）、1（グループ・帯域別）、2（全帯域 M/S）を受理し、指定された帯域に逆量子化後の `L=M+S`、`R=M−S` を適用します。予約値 3 は拒否します。通常の構成に加え、SBR の不使用を明示する同期拡張を受理します。`EXT_FILL` 型のフィル要素は長さと範囲を検査して読み飛ばします。他の周波数ではモノラルの `ONLY_LONG_SEQUENCE` かつ `max_sfb=0` の入力を受理します。

強度ステレオ、PNS、pulse、TNS、gain control、SBR、`EXT_FILL` 以外のフィル拡張、PCE によるチャネル構成、複数音声要素を持つアクセスユニットは対象外です。Niconico の実 AAC の再生と AAC-LC 規格全体への適合性は未検証です。

取得側が URI の解決、スキーム・オリジンの確認、認可済みのリクエスト、帯域選択、再試行を担当します。このモジュールはファイルやネットワークを開きません。HLS の `METHOD=NONE` 以外のキー指定とセッションキー、対応範囲外の MP4 保護情報や外部データ参照を拒否します。バイト範囲、LL-HLS のパーツ・差分、MP4 の edit list、TS、汎用 MP4、汎用の AVC/AAC ビットストリームは今回の対象外です。

パーサーは HLS を 1 MiB、行を 8 KiB、種類ごとの項目数を 4096、MP4 初期化データを 4 MiB、フラグメントを 32 MiB に制限します。MP4 の同階層ボックスは 4096、トラック数は 32、フラグメント入力あたりのサンプルは 16384 が上限です。この AAC 復号経路はアクセスユニットを 4096 バイトに制限します。サンプルの `mdat` 範囲、ランの重複、トラックとサンプルの対応、時刻のオーバーフローも検査します。

## 依存関係と出典

実行時のメディア処理には V と V 標準ライブラリを使います。AAC の符号表と帯域境界は、下記のライセンスに従って数値を V のデータに変換しています。構文、逆量子化、窓と変換・重畳は V で実装しています。

UI は [公式 vlang/ui](https://github.com/vlang/ui) とその標準描画境界を想定しています。Windows 側の描画 API には復号済みの映像、音声出力 API には復号済みの PCM を渡す設計です。V のビルド用 C ツールチェーン、UI の描画基盤、Windows への音声出力はコーデック実装と区別します。FFmpeg、libmpv、LibVLC、OS 提供デコーダ、WebView を実行時のデマルチプレクスや復号に使いません。FFmpeg は任意のオフライン照合テストでだけ起動します。AVC／AAC の配布時の特許ライセンスは、ソースの出典とは別に確認が必要です。

- プレイリストと fMP4 セグメントの制約。 [RFC 8216](https://www.rfc-editor.org/rfc/rfc8216.html)・[W3C ISO BMFF Byte Stream Format](https://www.w3.org/TR/mse-byte-stream-format-isobmff/)
- ボックス、サンプル記述、AVC 設定レコード。 [ISO/IEC 14496-12](https://www.iso.org/standard/83102.html)・[ISO/IEC 14496-15](https://www.iso.org/standard/89118.html)
- AVC の SPS/PPS、スライス、I_PCM と AAC の AudioSpecificConfig、AAC-LC の要素構造。 [ITU-T H.264](https://www.itu.int/rec/T-REC-H.264)・[ISO/IEC 14496-3](https://www.iso.org/standard/76383.html)
- AAC の構文、逆量子化、フィルタバンク、符号表番号は ISO/IEC 14496-3 Subpart 4 と ISO/IEC 13818-7 の共通の AAC 部分を参照しました。CPE と ICS は 13818-7 の 8.3、M/S は 12.1 に記載されています。 [ISO/IEC 14496-3:2019](https://www.iso.org/standard/76383.html)・[ISO/IEC 13818-7:2006](https://www.iso.org/standard/43345.html)
- 符号表と帯域境界の数値の出典は Apache-2.0 の Ittiam libxaac 固定版 `2fbadd57bca46693b7a077bcf1513131106d960c` です。C の符号長・符号語を復号木に、帯域幅を累積オフセットに変換しました。生成 V ファイルに著作権、貢献者、変更を記載し、上流の [LICENSE](licenses/libxaac/LICENSE) と [NOTICE](licenses/libxaac/NOTICE) を同梱しています。Astra が上流の両ファイルと再配布条件を独立に確認しました。 [符号表の固定ソース](https://github.com/ittiam-systems/libxaac/blob/2fbadd57bca46693b7a077bcf1513131106d960c/encoder/ixheaace_rom.c#L807)・[帯域幅の固定ソース](https://github.com/ittiam-systems/libxaac/blob/2fbadd57bca46693b7a077bcf1513131106d960c/decoder/ixheaacd_aac_rom.c#L51)・[Apache-2.0](https://www.apache.org/licenses/LICENSE-2.0)

表を再生成する場合は、固定リビジョンをチェックアウトした libxaac ディレクトリを指定します。変換スクリプトは Python 3 の標準ライブラリで、出力の全符号語について接頭語の衝突と復号木の完全性を検証します。

```sh
python3 docs/media/generate_aac_tables.py /path/to/libxaac > modules/media/aac_tables.v
```

## 再現手順

リポジトリルートで実行します。標準テストは V 0.5.1 だけで実行できます。

```sh
v fmt -verify modules/media
v test modules/media
```

Linux で FFmpeg 7.1.5 を PATH に置くと、合成した `H.264`／AAC の独立した復号と HLS への再多重化も照合できます。テストが一時ディレクトリ内に素材を生成し、終了時に削除します。

```sh
v -stats -d media_reference test modules/media
```

| 合成ベクトル | 照合する出力 |
| --- | --- |
| 16×16 H.264 Baseline IDR、I_PCM 1マクロブロック。Y の先頭に `00 00 01`、Cb と Cr に別々の定数を入れる。 | Y、Cb、Cr を順に連結した 384 バイト。SHA-256 `4cdc12d6bf6d2996d2f3b30d12a52e385c763950be35a39ae8cb0b82aff61667`。 |
| 48 kHz AAC-LC モノラル、ASC `1188`、アクセスユニット `00c80007`。 | 1024 個のゼロの符号付き 16 ビット PCM。リトルエンディアンで SHA-256 `e5a00aa9991ac8a5ee3109844d84a55583bd20572ad3ffcd42792f3c36b183ad`。 |
| 44.1 / 48 kHz AAC-LC モノラル。絶対値 2 の係数を含む 2 フレーム、続いてスペクトル帯域ゼロの 2 フレーム。 | FFmpeg のネイティブ AAC デコーダーと先頭から全 4096 サンプル／周波数を照合。時間位置・利得を補正せず、16 ビット PCM の最大絶対誤差の許容値は 1 LSB。FFmpeg 7.1.5 で両周波数とも 0 LSB。3 フレーム目は直前の重畳による非ゼロ PCM、4 フレーム目は全サンプルがゼロ。 |

圧縮 AVC の独立照合ベクトルについては [AVC 復号の詳細](h264-intra.md) を参照してください。標準テストでは、さらに 32×32 のマクロブロック配置、PTS が負になる符号付きオフセット、複数トラックとラン、入力の途中切断、サイズ・サンプル数の上限、保護情報や対応外ビット列の拒否を検査します。AAC では符号・差分の効いた PCM、飽和、リセット、入力の拒否後に残る重畳も検査します。

### エンコーダー出力の検証

基準版 `8c7858d` では、FFmpeg 7.1.5 で 0.185 秒の合成 PCM を AAC-LC に圧縮した 44.1 / 48 kHz の小さな標本を調べました。ステレオは 128 kbps で、左を 440 / 990 Hz、右を 554 / 1260 Hz とし、AudioSpecificConfig のチャネル設定で拒否されました。モノラルを 64 kbps で PNS・TNS 無効にすると、全 19 アクセスユニットが 152〜284 バイトで、基準版の 64 バイト上限で拒否されました。先頭に `FIL` があり、開始・短・停止窓と KBD 長窓、最大 44 帯域、複数のスペクトル符号表を観測しました。PNS を有効にした別のモノラル標本では、現版でもコードブック 13 のフレームを拒否します。

参照テストは 440 / 990 Hz の合成 PCM を FFmpeg のネイティブ AAC-LC エンコーダーで 64 kbps の fMP4 に圧縮します。PNS と TNS は生成時に無効にします。純 V は `parse_init`、`demux_fragment`、`AacDecoder.decode` を使い、FFmpeg 側は同じアクセスユニットを ADTS にコピーして参照 PCM を得ます。両方とも初回の priming・末尾の padding を含む全サンプルを照合し、時間位置と利得は補正しません。Astra がこの比較条件と機能範囲を独立レビューしました。

| 周波数 | フレーム | 比較サンプル数 | PCM ピーク | 最大絶対誤差（許容 1 LSB） | RMS 誤差 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 44.1 kHz | 9 | 9216 | 6301 LSB | 1 LSB | 0.02329 LSB |
| 48 kHz | 10 | 10240 | 6540 LSB | 1 LSB | 0.01712 LSB |

### ステレオのエンコーダー出力

FFmpeg 7.1.5 のネイティブ AAC-LC エンコーダーで、440 / 990 Hz の合成 PCM を 128 kbps の fMP4 に圧縮します。44.1 / 48 kHz ごとに左のみ、右のみ、同相、逆相の 4 標本を生成します。PNS、TNS、強度ステレオは無効にし、M/S の選択はエンコーダーに委ねます。各周波数で独立窓と、共通窓の M/S マスク 0・1・2 のすべてが観測されました。

純 V 側は fMP4 から、FFmpeg 側は同じアクセスユニットを移した ADTS から復号します。各アクセスユニットに 1024 サンプル／チャネルがあり、デコード順の PTS・DTS と左右の配列位置を検査します。priming と padding を含む全サンプルを、時間位置・利得の補正なしで比較します。

| 周波数 | AU 数／標本 | サンプル数／標本・チャネル | 最大誤差 L / R（許容 1 LSB） | 4 標本で最大の RMS 誤差 |
| --- | ---: | ---: | ---: | ---: |
| 44.1 kHz | 9 | 9216 | 1 / 1 LSB | 0.02329 LSB |
| 48 kHz | 10 | 10240 | 1 / 1 LSB | 0.02795 LSB |

片側入力では反対側の全サンプルがゼロでした。同相標本の左右差は最大 24 LSB、逆相標本の左右和は全サンプルでゼロでした。純 V テストでは、右チャネルの切断、予約マスク、強度ステレオの符号表、終端後の余分なデータを拒否し、その次の正常 AU が対照デコーダーと左右とも完全に一致することを検査します。Astra が CPE・M/S の仕様、参照条件、左右の状態検査を独立にレビューしました。

Linux 上で `x86_64-w64-mingw32-gcc` が PATH にある状態なら、Windows x64 向け標準テストをクロスビルドできます。Windows 上での実行と音声出力は未検証です。

```sh
v -skip-running -os windows -arch amd64 -gc none -o /tmp/media-test.exe modules/media/media_test.v
```

## 一般動画の再生に残る作業

- H.264 は P/B の画面間予測、CABAC、参照画像、複数スライスと表示順を実装し、動きのある連続フレームを独立した復号結果と照合する。
- AAC は強度ステレオ、PNS、TNS へ対応を広げ、既定設定のエンコーダー出力や実素材を検証する。
- 許諾済みの素材から、必要なコンテナ機能とタイムラインの条件を確定する。別プレイリスト音声との同期、シーク、停止と再開、Windows での映像・音声出力を統合して実機で確かめる。
