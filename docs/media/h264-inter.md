# H.264 Baseline の時系列復号

`media.new_avc_decoder(track)` は fMP4 の1トラックに対応するデコーダーを作ります。分離した `Sample` を復号順に `AvcDecoder.decode` に渡すと、Y・Cb・Cr の平面と元の PTS・timescale が返ります。IDR 専用の `media.decode_avc` も利用できます。

このページの対応表は Baseline のものです。同じ時系列 API は縦横それぞれ1〜4マクロブロックの High CABAC I/P も扱います。 [High CABAC の対応範囲](h264-cabac.md)

Linux 最適化ビルドで断続的に起きる Baseline 試験失敗には、デマルチプレクサが返したサンプルのデータ保持を単独で調べる再現例があります。 [再現手順と対照結果](baseline-gc.md)

| 項目 | 対応範囲 |
| --- | --- |
| シーケンス | プログレッシブ Baseline／Constrained Baseline の 8 ビット 4:2:0、クロップなし、POC type 2。最大512マクロブロック。SPS/PPS は各1個、SPS の最大参照数は1枚、PPS の既定のリスト0参照数は1。 |
| 参照管理 | IDR で開始または再同期。直前の復号に成功した参照画像1枚をリスト0のインデックス0として使う。参照 P は `frame_num` が1ずつ進み、SPS の上限で周回する。 |
| スライス | fMP4 サンプルあたり IDR NAL または単一の参照 P NAL 1個。マクロブロックはラスタ順。IDR と P はどちらもデブロッキングの有効・無効に対応。 |
| P マクロブロック | `P_Skip`、`P_L0_16x16`、`P_L0_16x8`、`P_L0_8x16`。明示ブロックは CAVLC 輝度・色差残差に対応。輝度は四分の一画素、4:2:0 色差は八分の一画素の動きに対応。ピクチャ端は参照画素を拡張する。 |

動きベクトルの候補は、分割左上を基準に左（A）、上（B）、右上（C）を参照します。C が未復号または画面外なら左上（D）に置き換えます。候補はマクロブロック内の復号済み分割も含み、4×4 の格子で参照します。16×8 は上・下の順に復号して B・A、8×16 は左・右の順に復号して A・C を優先します。優先候補が使えない場合は単独候補または成分ごとの中央値を使います。P-skip では左・上の利用可否とゼロベクトルの条件を適用します。

明示分割は水平・垂直の MVD を分割順に読み、その後にマクロブロック共通の coded block pattern と残差を読みます。MVD と復元したベクトルはそれぞれ符号化範囲とレベル・VUI の制約を検査します。画面内に収まる整数位置の矩形は参照画素を直接コピーします。

アクセスユニット全体と RBSP 末尾を検証してから参照を更新します。返す画素平面と内部参照は別の配列です。初回 IDR の欠落、フレーム番号の飛びや重複、参照平面の不整合、異常なスキップ数、切り詰め、余剰データ、および次の対象外条件ではエラーを返し、最後に成功した参照を保持します。壊れた入力を差し替えて再試行するか、新しい IDR まで進めて再同期できます。初期化セグメントが変わった場合は新しいデコーダーを作ります。

対象外の構文は、`P_8x8`・`P_8x8ref0` とそのサブ分割、P のイントラ混在、重み付き予測、参照リスト変更、複数・長期参照、適応型参照マーキング、非参照 P、B、High、CABAC、複数スライスです。

参照管理と構文は ITU-T H.264（2024年8月版）の §7.3.4–7.3.5、Table 7-13、§8.2.1.3、§8.2.4、§8.2.5.3 に基づきます。分割順と隣接位置は §6.4.2.1・§6.4.11.7、動きベクトルは §8.4.1.1・§8.4.1.3–8.4.1.4、整数・分数位置の参照は §8.4.2.2、CAVLC の符号化ブロックパターンは Table 9-4(a) に基づきます。 [ITU-T H.264](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

## 分数画素とピクチャ端

輝度の半画素位置は係数 `1, −5, 20, 20, −5, 1` の6タップで計算します。斜めの半画素では中間値を丸めず、2段目の後に 8 ビットへクリップします。四分の一画素は規格の組み合わせで整数・半画素を丸め平均します。色差は各軸八分の一画素の位相で4点の双線形補間を行います。負の動きベクトルの整数部は床方向に丸め、位相は非負にします。

画面外を読む場合は、補間位置全体ではなく各タップの座標を端に制限します。VUI が画面外参照を禁止している場合は、対応するタップが画像内に収まらなければエラーです。動きベクトルの範囲には Annex A のレベル上限と、VUI の上限の厳しい方を使います。このエラーでも最後に成功した参照を保持します。 [ITU-T H.264 §8.4.2.2、Table 8-12、Annex A、§E.2.1](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

## P マクロブロックの残差

Inter 用の coded block pattern から、輝度の4個の 8×8 グループと 4:2:0 色差の DC／AC の有無を得ます。輝度は 4×4 の全16係数、色差は 2×2 DC と各 4×4 の15 AC 係数を読みます。各平面の左・上の非ゼロ係数数から CAVLC の `nC` を導出します。未符号化と P-skip の隣接ブロックは利用可能で係数数ゼロです。画像端で利用できない隣接ブロックとは別の扱いです。色差 DC は専用表を使い、AC の係数数には含めません。

QP はスライス値から開始します。残差がある明示マクロブロックの `mb_qp_delta` は −26〜25 を検証してから加算し、52 を法に更新します。残差ゼロと P-skip では直前の QP を保持します。色差 QP は PPS のオフセットと規格の変換表から導出します。逆量子化と逆変換のあと、残差を予測画素へ加算して 0〜255 にクリップします。

不正な coded block pattern、範囲外の QP 差分、空の符号化グループ、不整合な色差 DC／AC、切り詰めた残差を拒否します。画素と次の参照番号はアクセスユニット全体を検証してから確定します。 [ITU-T H.264 §7.3.5.3、§7.4.5、§8.5、§9.2](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

## P のデブロッキング

`disable_deblocking_filter_idc=0` で有効、1 で無効です。ヘッダーに指定がない場合は idc=0 とゼロのオフセットを推定します。2 は同じスライスの境界にだけ適用し、対象の単一スライスでは 0 と同じ結果になります。不正な idc と、−6〜6 の範囲外の `slice_alpha_c0_offset_div2` または `slice_beta_offset_div2` を拒否します。

輝度の各4サンプル区間について、境界両側の 4×4 ブロックのいずれかに非ゼロ輝度係数があれば境界強度 `bS=2` です。それ以外で両側の分割が実際に使った動きベクトルの水平または垂直成分差が四分の一輝度画素単位で4以上なら `bS=1`、残りは `bS=0` です。判定はマクロブロックの内側にも適用します。4:2:0 色差は対応する輝度の強度を色差2サンプルずつ使います。

隣接マクロブロックの QP を丸め平均し、符号化されたスライスオフセットの2倍を加えます。色差は各マクロブロックの QP を個別に色差 QP へ写像してから平均します。マクロブロックをラスタ順に処理し、それぞれで縦境界のあとに横境界を処理します。RBSP 末尾の検証が済んでからフィルターを適用し、表示と次の参照に同じ再構成結果を使います。 [ITU-T H.264 §7.4.3、§8.7、Tables 8-16・8-17](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

## 合成動画での照合

`modules/media/testdata/avc_inter/motion.mp4` は libx264 を含む FFmpeg 7.1.5 で生成した 96×32、5 fps の IDR・P・P です。左半分を固定し、右半分を毎フレーム2輝度画素ずつ移動させました。各 P には残差ゼロの明示ブロックが4個、P-skip が8個あり、うち2個の P-skip が非ゼロの動きを使います。

V のテストは3個の fMP4 フラグメントを分離して順に復号し、参照出力と全13,824バイトを比較します。直前の画像と異なる Y・Cb・Cr のサンプルは P1 が2,304、P2 が2,208です。

分数画素のテスト素材は `modules/media/testdata/avc_inter_fractional` にあります。

| 素材 | 照合範囲 |
| --- | --- |
| `phases.mp4` | 16×16 の I_PCM を毎回参照として復号し、動きベクトルの異なる P を68ケース照合。輝度16位相、色差64位相、追加4個の端・画面外ベクトルで、P の全26,112バイトを比較する。 |
| `motion.mp4` | libx264 が生成した 96×32 の IDR・P・P。各 P に四分の一輝度画素単位の `(−5, 0)` を使う明示4ブロックと P-skip 2ブロックがある。全13,824バイトを比較し、P1 は2,304、P2 は2,272サンプルの変化を確認する。 |

異常入力を拒否したあとに正しい入力を再試行できること、IDR から再開できること、4ビットの `frame_num` が周回することも検査します。

```sh
v test modules/media
```

FFmpeg は生成とオフライン照合に使います。ライブラリの実行時依存は V 標準ライブラリです。素材を再生成して照合するには Python 3 と libx264 付き FFmpeg を使います。

```sh
ref_dir="$(mktemp -d)"
python3 modules/media/testdata/avc_inter/generate.py "$ref_dir"
NICO_AVC_INTER_TESTDATA="$ref_dir" v test modules/media
```

分数画素の素材と libx264 の動画を再生成するには、同じ一時ディレクトリへ以下の2種類を出力します。

```sh
fractional_dir="$(mktemp -d)"
python3 modules/media/testdata/avc_inter_fractional/generate.py "$fractional_dir"
python3 modules/media/testdata/avc_inter/generate.py --fractional "$fractional_dir"
NICO_AVC_FRACTIONAL_TESTDATA="$fractional_dir" v test modules/media
```

残差素材は `modules/media/testdata/avc_inter_residual` にあります。3系列とも IDR・P・P で、全18,432サンプルを FFmpeg と比較します。

| 素材 | 照合範囲 |
| --- | --- |
| `residual.mp4` | libx264 が生成。P1 は明示3ブロックと skip 1ブロック。各平面が一定値の参照から残差なしの P を別に復号すると予測値は変わらない。残差ありの P1 では Y の121サンプル、Cb・Cr の各28サンプルが変化し、全 skip の P2 がその画像を参照する。 |
| `qp.mp4` | 上記の合成素材から `mb_qp_delta` だけを +25、+12、−26 にした別系列。QP は 22 → 47 → 7 → 33。周回と、その結果が続く P に伝わることを照合する。 |
| `texture.mp4` | libx264 が生成した2マクロブロック行の 64×32 動画。上のマクロブロック行から得る係数数と、輝度・色差で `nC ≥ 8` を使うブロックを含む。全9,216サンプルを比較する。 |

```sh
residual_dir="$(mktemp -d)"
python3 modules/media/testdata/avc_inter_residual/generate.py "$residual_dir"
NICO_AVC_RESIDUAL_TESTDATA="$residual_dir" v test modules/media
```

デブロッキング素材は `modules/media/testdata/avc_inter_deblock` にあります。3系列・9画像の全23,040サンプルを FFmpeg と比較します。

| 素材 | 照合範囲 |
| --- | --- |
| `residual.mp4` と `control.mp4` | 64×16 の libx264 IDR・P・P と、その P1 のフィルター設定だけを変更した対照。MP4 の差は2ビットで、IDR と P2 の符号化データは同一。P1 の Y は63、Cb・Cr は各2サンプルが変わり、全マクロブロックが P-skip の P2 にも同じ差が残る。 |
| `motion.mp4` | 96×32 の libx264 IDR・P・P。両 P は残差ゼロで、動きベクトル差による `bS=1` を使う。オフセットの符号化値は alpha／beta とも +6。 |

単体試験では、動きベクトル各成分の閾値、残差と動きベクトルの優先順位、輝度と色差のクリップ値、色差 QP の平均順、単一スライスの idc=2 と省略時の動作、不正なヘッダーや末尾のデータを検査します。

```sh
deblock_dir="$(mktemp -d)"
python3 modules/media/testdata/avc_inter_deblock/generate.py "$deblock_dir"
NICO_AVC_INTER_DEBLOCK_TESTDATA="$deblock_dir" v test modules/media
```

分割素材は `modules/media/testdata/avc_inter_partitions` にあります。3系列・9画像の全13,824サンプルを FFmpeg と比較します。

| 素材 | 照合範囲 |
| --- | --- |
| `encoder.mp4` | 64×32 の libx264 IDR・P・P。P1 の2マクロブロック行それぞれに skip、16×8、8×16、skip を配置。両モードで分割ごとの MV が異なり、4個の明示マクロブロックは残差ゼロ。P2 は全 skip で P1 と一致。 |
| `partitions.mp4` と `control.mp4` | 32×16 の規格合成。P1 は16×8 の上・下で `(0,0)`・`(8,0)`、8×16 の左・右で `(0,8)`・`(0,0)` を使う。単位は四分の一輝度画素。P1 のフィルターだけを無効にした対照との差は Y 124、Cb・Cr 各23サンプルで、水平・垂直の内部分割境界の変化と、同じ符号化 P2 への伝播を確認する。 |

単体試験では優先候補の選択、右端での C から D への切り替え、未復号候補、分割済みの隣接マクロブロックを使う P-skip、壊れた第2分割を拒否したあとの復号再試行を検査します。

```sh
partitions_dir="$(mktemp -d)"
python3 modules/media/testdata/avc_inter_partitions/generate.py "$partitions_dir"
NICO_AVC_INTER_PARTITIONS_TESTDATA="$partitions_dir" v test modules/media
```

Windows x64 の検証用 EXE は V 0.5.1 と MinGW-w64 GCC 14.2 でクロスリンクできます。Windows 実機での実行は未検証です。

```sh
build_dir="$(mktemp -d)"
v -os windows -gc none -o "$build_dir/avc_inter_test.c" modules/media/avc_inter_test.v
x86_64-w64-mingw32-gcc -std=gnu11 -municode \
  -o "$build_dir/avc_inter_test.exe" "$build_dir/avc_inter_test.c" \
  -ldbghelp -lws2_32 -ladvapi32
```

## FFmpeg FATE の外部対照

2026-12-02 に、以下の公開 FATE サンプル2本を Codex Cloud で取得し、先頭6アクセスユニットを再エンコードなしで fMP4 に格納して時系列 API の初期化を試しました。SPS/PPS は `avcC` に保持し、パケット内の重複するパラメータセットと SEI・AUD を除きました。プロファイルは `ffprobe`、参照数と POC は FFmpeg の `trace_headers` で確認しました。個別ファイルの再配布ライセンスは公開索引と公式手順で確認できなかったため、確認はローカル実行に限定しました。P のデブロッキング追加後も保存済みの fMP4 が同じ理由で拒否されることを確認しました。 [FATE の公開索引](https://fate-suite.ffmpeg.org/h264-conformance/)・[FFmpeg FATE 公式手順](https://ffmpeg.org/fate.html#Using-FATE-from-your-FFmpeg-source-directory)

| 元の入力 | SHA-256 | プロファイル | 最初の対象外条件 | 参照との差 |
| --- | --- | --- | --- | --- |
| `BA3_SVA_C.264` | `f21e84fb480d24d1d912cc61d6487afd4f05b9a4956536313715a5741e3b695b` | Extended、Level 2.1、176×144 | 初期化時に `profile_idc=88` を拒否。 | 受理0画像。比較なし。 |
| `BA_MW_D.264` | `47c59fbe8de6edad04457b8b412579d10cf6ecf87393f252cb2493f9c20dca32` | Constrained Baseline、Level 1、176×144 | 初期化時に POC type 0 と複数参照を拒否。SPS の最大参照数と PPS の既定 L0 参照数はいずれも4。 | 受理0画像。比較なし。 |

ブランチに含めるバイナリはこのリポジトリで生成した合成素材に限ります。

## 実配信に向けた次の検証区切り

現行のニコニコ配信の全画質・全素材に共通する AVC 構成は未確認です。将来、利用条件を確認した素材で SPS・PPS・スライスから必要な組み合わせを調べ、次の項目を個別と組み合わせの両方で照合します。

合成 High P/B スライスの skip・終端をビン単位で、縦横それぞれ1〜4マクロブロックの High CABAC IDR/P を画素単位で検証しています。 [CABAC 算術基盤と画素照合](h264-cabac.md)

| 項目 | 実装と検証の条件 |
| --- | --- |
| High と CABAC | High の SPS/PPS、スケーリングリストと 8×8 変換、CABAC の初期化・コンテキスト・終端処理など、対象ストリームが使用する構文を追加する。CAVLC の既存回帰に加え、CABAC の I/P 連続画像と壊れたアクセスユニットを照合する。 |
| 複数参照 | POC type 0 など対象の画像順序を扱い、DPB、参照ピクチャマーキング、参照リスト構築・変更、分割ごとの参照を検証する。画素と各アクセスユニットの参照選択を確認する。 |
| B と表示順 | L0／L1、双方向と direct 予測、必要な重み付き予測を追加する。fMP4 の復号順と表示順、PTS の並べ替え、および IDR・discontinuity からの再開を連続画像で検証する。 |

上の組み合わせを独立デコーダーの画素・表示順と照合するまで、実配信の再生対応は未検証とします。 [ITU-T H.264 §8.2、§8.4–8.5、§9.3、Annex A](https://www.itu.int/rec/T-REC-H.264-202408-S/en)
