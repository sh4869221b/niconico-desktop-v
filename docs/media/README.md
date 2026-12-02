# HLS と純 V メディアコア

`modules/media` は、許可を得て取得済みの非暗号化 HLS と fMP4 のバイト列を受け取り、コンテナから圧縮サンプルを取り出します。対応するサンプルは純 V で Y′CbCr 4:2:0 の平面または符号付き 16 ビット PCM に復号します。最初の対象は Windows デスクトップの再生経路で、現時点で検証済みの素材は合成ベクトルです。

## 対応範囲とコンポーネント境界

| API | 対応範囲 |
| --- | --- |
| `parse_playlist` | UTF-8 のマスター／メディアプレイリスト、画質候補、代替音声の参照、`EXT-X-MAP`、メディアシーケンス、discontinuity の境界と番号。URI は受信時の文字列を保持する。 |
| `parse_init`、`demux_fragment` | 自己完結した初期化セグメントと、`default-base-is-moof` を使うフラグメント。`avc1`、`mp4a`、`trex`／`tfhd`／`trun` の既定値と上書き、`tfdt`、複数のランとトラック。 |
| `decode_avc` | H.264 Baseline、8 ビット 4:2:0、プログレッシブ、デブロッキング無効。SPS/PPS 各1個と、全マクロブロックが I_PCM の単一 IDR スライス。最大 1920×1088。 |
| `decode_aac`、`new_aac_decoder`、`AacDecoder.decode` | AAC-LC モノラル、1024 サンプルの `ONLY_LONG_SEQUENCE`、単一チャネル要素。44.1 / 48 kHz の正弦窓の先頭 4 スケールファクタ帯域までを復号し、逆量子化、IMDCT、窓の重畳を経て符号付き 16 ビット PCM を出力する。 |

DTS は `tfdt` から各サンプルの duration を積算し、PTS は DTS に composition offset を加算します。オフセットは `trun` v0 では符号なし、v1 では符号付きです。値はトラック固有の整数 tick と timescale で返します。呼び出し側は再生時計へ変換し、discontinuity で状態を切り替えます。サンプルのデータは入力フラグメントを参照するため、利用中の入力とサンプルを読み取り専用として扱います。

連続音声はトラックごとに `new_aac_decoder(track)` でデコーダーを作り、`AacDecoder.decode(sample)` に復号順で渡します。各呼び出しで 1024 サンプルと入力の PTS・timescale を返します。フレーム末尾の窓付き IMDCT 出力を次のフレームへ加算するため、スペクトル帯域ゼロのフレームにも直前の音が残ることがあります。破損・対応外のフレームを拒否した場合は重畳状態を保持します。シークや discontinuity には `reset()`、トラック設定の切り替えには新しいデコーダーを使います。`decode_aac(track, sample)` は初期重畳ゼロでの単一フレーム復号です。

スペクトルを含む経路は、現在・直前の窓形状が正弦、セクションが `ZERO_HCB` または HCB7、HCB7 の両成分の絶対値が 0〜2、スケールファクタ差分が −1・0・+1 の範囲です。従来の `max_sfb=0` の入力は、既存の周波数と正弦・KBD 窓形状を受理します。短窓・遷移窓、KBD 窓を使う非ゼロ復号、上記以外の帯域・符号、ステレオ、PNS、pulse、TNS、gain control、追加要素は対象外です。一般の AAC-LC ストリームや Niconico の実 AAC は再生対象外で、AAC 規格全体への適合性は未検証です。

取得側が URI の解決、スキーム・オリジンの確認、認可済みのリクエスト、帯域選択、再試行を担当します。このモジュールはファイルやネットワークを開きません。HLS の `METHOD=NONE` 以外のキー指定とセッションキー、対応範囲外の MP4 保護情報や外部データ参照を拒否します。バイト範囲、LL-HLS のパーツ・差分、MP4 の edit list、TS、汎用 MP4、汎用の AVC/AAC ビットストリームは今回の対象外です。

パーサーは HLS を 1 MiB、行を 8 KiB、種類ごとの項目数を 4096、MP4 初期化データを 4 MiB、フラグメントを 32 MiB に制限します。MP4 の同階層ボックスは 4096、トラック数は 32、フラグメント入力あたりのサンプルは 16384 が上限です。この AAC 復号経路はアクセスユニットを 64 バイトに制限します。サンプルの `mdat` 範囲、ランの重複、トラックとサンプルの対応、時刻のオーバーフローも検査します。

## 依存関係と出典

実行時のメディア処理には V と V 標準ライブラリを使います。追加のメディア依存を導入する場合は V 製とし、取り込むソースの URL、固定リビジョン、ライセンス、必要な帰属を記録します。本実装は公開仕様から記述しており、MyGo、Zig、既存デコーダのソースは取り込んでいません。MyGo 版は再生機能の比較にのみ参照しました。

UI は [公式 vlang/ui](https://github.com/vlang/ui) とその標準描画境界を想定しています。Windows 側の描画 API には復号済みの映像、音声出力 API には復号済みの PCM を渡す設計です。V のビルド用 C ツールチェーン、UI の描画基盤、Windows への音声出力はコーデック実装と区別します。FFmpeg、libmpv、LibVLC、OS 提供デコーダ、WebView を実行時のデマルチプレクスや復号に使いません。FFmpeg は任意のオフライン照合テストでだけ起動します。AVC／AAC の配布時の特許ライセンスは、ソースの出典とは別に確認が必要です。

- プレイリストと fMP4 セグメントの制約。 [RFC 8216](https://www.rfc-editor.org/rfc/rfc8216.html)・[W3C ISO BMFF Byte Stream Format](https://www.w3.org/TR/mse-byte-stream-format-isobmff/)
- ボックス、サンプル記述、AVC 設定レコード。 [ISO/IEC 14496-12](https://www.iso.org/standard/83102.html)・[ISO/IEC 14496-15](https://www.iso.org/standard/89118.html)
- AVC の SPS/PPS、スライス、I_PCM と AAC の AudioSpecificConfig、AAC-LC の要素構造。 [ITU-T H.264](https://www.itu.int/rec/T-REC-H.264)・[ISO/IEC 14496-3](https://www.iso.org/standard/76383.html)
- AAC の帯域境界、逆量子化、フィルタバンク、符号語は ISO/IEC 14496-3 Subpart 4 と、共通の AAC 構文を示す ISO/IEC 13818-7:2004 の Annex A（A.1・A.8）を参照しました。実装に記述したのは相互運用に必要な 3 個のスケールファクタ差分と 9 個のスペクトル符号語の対応です。規格本文・表全体や FFmpeg のコード・配列の転載は含みません。Astra が規格、符号表の出典と利用条件、独立比較条件を別途レビューしました。 [ISO/IEC 13818-7:2004](https://www.iso.org/standard/40886.html)・[ISO の利用条件](https://www.iso.org/copyright.html)・[FFmpeg 符号表のライセンス表示](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavcodec/aactab.c)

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
| 44.1 / 48 kHz AAC-LC モノラル。絶対値 2 の係数を含む 2 フレーム、続いてスペクトル帯域ゼロの 2 フレーム。 | FFmpeg のネイティブ AAC デコーダーと先頭から全 4096 サンプル／周波数を照合。時間位置・利得を補正せず、16 ビット PCM の最大絶対誤差の許容値は 1 LSB。FFmpeg 7.1.5 で両周波数とも 0 LSB。3 フレーム目は直前の重畳による非ゼロ PCM、4 フレーム目は全サンプルがゼロ。 |

標準テストでは、さらに 32×32 のマクロブロック配置、PTS が負になる符号付きオフセット、複数トラックとラン、入力の途中切断、サイズ・サンプル数の上限、保護情報や対応外ビット列の拒否を検査します。AAC では符号・差分の効いた PCM、飽和、リセット、入力の拒否後に残る重畳も検査します。

Astra は別の 48 kHz の合成 4 フレームを使い、FFmpeg の浮動小数点出力と数式から独立に計算した全 4096 サンプルを照合しました。最大絶対誤差は `1.02 × 10⁻⁸` フルスケールで、許容値 `1 × 10⁻⁶` 内でした。

Windows 向けには、V 0.5.1 と LLVM-MinGW 20261117 で標準テストと AAC API の呼び出し例を x64 PE32+ にクロスビルドしました。Windows 上での実行と音声出力は未検証です。Linux 上で `x86_64-w64-mingw32-gcc` が PATH にある状態なら、標準テストのクロスビルドを再現できます。

```sh
v -skip-running -os windows -arch amd64 -gc none -o /tmp/media-test.exe modules/media/media_test.v
```

## 一般動画の再生に残る作業

- H.264 は CAVLC／CABAC の残差、画面内・画面間予測、逆変換とデブロッキング、参照画像、複数スライス、B フレームの表示順を実装し、一般的なエンコーダが出す動きのある連続フレームを独立した復号結果と照合する。
- AAC は残りのコードブックと帯域、短窓・遷移窓、KBD、ステレオと必要な符号化ツールへ対応を広げ、エンコーダーが出力する一般的なストリームで連続フレームの PCM、サンプル数、チャンネル順を検証する。
- 許諾済みの素材から、必要なコンテナ機能とタイムラインの条件を確定する。別プレイリスト音声との同期、シーク、停止と再開、Windows での映像・音声出力を統合して実機で確かめる。
