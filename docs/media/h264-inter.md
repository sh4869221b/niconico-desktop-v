# H.264 Baseline の時系列復号

`media.new_avc_decoder(track)` は fMP4 の1トラックに対応するデコーダーを作ります。分離した `Sample` を復号順に `AvcDecoder.decode` に渡すと、Y・Cb・Cr の平面と元の PTS・timescale が返ります。IDR 専用の `media.decode_avc` も利用できます。

| 項目 | 対応範囲 |
| --- | --- |
| シーケンス | プログレッシブ Baseline／Constrained Baseline の 8 ビット 4:2:0、クロップなし、POC type 2。最大512マクロブロック。SPS/PPS は各1個、SPS の最大参照数は1枚、PPS の既定のリスト0参照数は1。 |
| 参照管理 | IDR で開始または再同期。直前の復号に成功した参照画像1枚をリスト0のインデックス0として使う。参照 P は `frame_num` が1ずつ進み、SPS の上限で周回する。 |
| スライス | fMP4 サンプルあたり IDR NAL または単一の参照 P NAL 1個。マクロブロックはラスタ順。IDR のデブロッキングは従来どおり。P の `disable_deblocking_filter_idc` は明示的な 1 が必要。 |
| P マクロブロック | `P_Skip` と `P_L0_16x16`。明示ブロックは残差ゼロ。両成分の動きベクトルは四分の一輝度画素単位で 8 の倍数。参照矩形全体が画像内に収まる。 |

動きベクトルは左・上・右上の復号済みブロックを使い、右上が欠ける場合は左上を候補にします。隣接ブロックの利用可否と参照インデックスに応じて、単独候補または成分ごとの中央値を使います。P-skip では左・上の利用可否とゼロベクトルの条件を適用します。8 の倍数に限定するため、輝度と 4:2:0 色差の両方で整数位置のコピーが成立します。

アクセスユニット全体と RBSP 末尾を検証してから参照を更新します。返す画素平面と内部参照は別の配列です。初回 IDR の欠落、フレーム番号の飛びや重複、参照平面の不整合、異常なスキップ数、切り詰め、余剰データ、および次の対象外条件ではエラーを返し、最後に成功した参照を保持します。壊れた入力を差し替えて再試行するか、新しい IDR まで進めて再同期できます。初期化セグメントが変わった場合は新しいデコーダーを作ります。

対象外の構文は、分数画素の補間、画面外の参照拡張、P の残差とデブロッキング、`P_L0_16x16` 以外の明示マクロブロック、重み付き予測、参照リスト変更、複数・長期参照、適応型参照マーキング、非参照 P、B、High、CABAC、複数スライスです。

参照管理と構文は ITU-T H.264（2024年8月版）の §7.3.4–7.3.5、Table 7-13、§8.2.1.3、§8.2.4、§8.2.5.3 に基づきます。動きベクトルは §8.4.1.1、§8.4.1.3–8.4.1.4、整数位置の参照は §8.4.2.2、残差ゼロの判定は Table 9-4(a) に基づきます。 [ITU-T H.264](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

## 合成動画での照合

`modules/media/testdata/avc_inter/motion.mp4` は libx264 を含む FFmpeg 7.1.5 で生成した 96×32、5 fps の IDR・P・P です。左半分を固定し、右半分を毎フレーム2輝度画素ずつ移動させました。各 P には残差ゼロの明示ブロックが4個、P-skip が8個あり、うち2個の P-skip が非ゼロの動きを使います。

V のテストは3個の fMP4 フラグメントを分離して順に復号し、参照出力と全13,824バイトを比較します。直前の画像と異なる Y・Cb・Cr のサンプルは P1 が2,304、P2 が2,208です。途中の異常入力を拒否したあとに続きが一致すること、IDR から再開できること、4ビットの `frame_num` が周回することも検査します。

```sh
v test modules/media
```

FFmpeg は生成とオフライン照合に使います。ライブラリの実行時依存は V 標準ライブラリです。素材を再生成して照合するには Python 3 と libx264 付き FFmpeg を使います。

```sh
ref_dir="$(mktemp -d)"
python3 modules/media/testdata/avc_inter/generate.py "$ref_dir"
NICO_AVC_INTER_TESTDATA="$ref_dir" v test modules/media
```

Windows x64 の検証用 EXE は V 0.5.1 と MinGW-w64 GCC 14.2 でクロスリンクできます。Windows 実機での実行は未検証です。

```sh
build_dir="$(mktemp -d)"
v -os windows -gc none -o "$build_dir/avc_inter_test.c" modules/media/avc_inter_test.v
x86_64-w64-mingw32-gcc -std=gnu11 -municode \
  -o "$build_dir/avc_inter_test.exe" "$build_dir/avc_inter_test.c" \
  -ldbghelp -lws2_32 -ladvapi32
```
