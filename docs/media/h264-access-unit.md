# H.264アクセスユニットのSEI、AUD、CABAC末尾

AVCCサンプルの1・2・4バイト長フィールドを読み、サンプル全体の並びを検証してから元のVCL NALを復号します。現在の表現は、先頭に任意のAUD 1個、その後に任意のSEI、最後にIDR・P・対応範囲内のBの単一スライスです。AUDのNALヘッダーとRBSP末尾を検証し、`primary_pic_type` がその画像種別を許可することを確認します。パラメータセットは引き続きavcCから読みます。インバンドSPS/PPS、複数VCL、VCL後のNALは拒否します。 [ITU-T H.264 V15 §§7.4.1.1、7.4.1.2.3、7.4.2.4、Table 7-5](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

SEIはtype 5の `user_data_unregistered` のみ扱います。メッセージの型とサイズの拡張、エミュレーション防止バイト、サイズ範囲、16バイト以上のUUID領域、独立した末尾 `0x80` を検査します。UUIDと残りのデータは復号結果に含めません。タイミング、バッファリング期間、リカバリーポイント、登録済みユーザーデータ、その他のSEIは明示的に拒否します。上限はサンプル4 MiB、NAL 32個、SEIメッセージ64個、SEIのNALヘッダーを除くエスケープ解除前の合計64 KiBです。 [ITU-T H.264 V15 §§7.3.2.3、7.3.2.3.1、D.1.7](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

## ネイティブ入力の照合

FFmpeg 7.1.5とlibx264 r3108（`31e19f9`）で、合成 `testsrc2` 640×360・30 fpsを直接fMP4へ出力します。エンコーダ出力のパケットそのままで復号します。

| 系列 | 照合結果 |
| --- | --- |
| `native_sei` | High、`veryfast`、固定QP 18、単一参照、Bなし。最初のサンプルに559バイトのtype 5 SEIとIDRがあります。既定の厳格モードでIDRとPの表示691,200サンプル・符号化領域706,560サンプルがFFmpegと完全一致しました。別の対照で規格に従ったAUDだけを先頭に追加し、同じ画素を確認しました。 |
| `default_x264` | 既定設定の3画像。厳格モードはIDRの末尾で拒否します。明示オプションでは未編集のIDR・P・非参照Bを復号し、表示1,036,800サンプル・符号化領域1,059,840サンプルがFFmpegと一致します。表示順はIDR・B・Pです。 |
| `default_x264_four` | 同じ既定設定の4画像。明示オプションでIDR・P・参照Bの全画素が一致します。後続BはL0の有効参照2枠で停止します。 |
| `default_x264_shifted` | 合成入力の先頭6画像を除いて既定設定で8画像を符号化します。明示オプションでIDR・P・非参照B・L0変更付きPの全画素が一致します。第5パケットの参照Bは MMCO 1 の対象を照合した後、L0 の有効参照2枠で拒否します。 |
| `reference_b` | 入力を48画像分進め、各Bリストの有効参照を1枠にした合成4画像。厳格モードで参照Bと、それを使う後続Bまで全画素が一致します。 |

破損対照は不正長、過大な型・サイズ拡張、SEIのエスケープ、短いUUID、末尾不正、SEIの予算、AUD順序、複数VCL、未対応SEIを検証します。表示タイミングSEIで失敗したPの後は、同じデコーダーで元のPを復号して参照を照合します。

## CABAC末尾の明示オプション

`new_avc_decoder` は厳格なCABAC末尾検証を使用します。`new_avc_decoder_with_options` で `AvcDecoderOptions{allow_x264_cabac_padding_bit: true}` を指定すると、圧縮CABAC IDR・P・対応範囲内のBで、最後のマクロブロックの終端ビンと停止ビットを検証した後、RBSP 最終バイトの最下位ビット1個を許容します。IDR/P の整列条件は従来どおり `00…01`、B は実測した6ビットの `000001` に限ります。追加のRBSPバイトがある場合は例外を適用しません。I_PCMの再始動後は厳格に検証します。SEIの内容による自動切り替えはありません。 [ITU-T H.264 V15 §§7.3.2.10、9.3.3.2.4](https://www.itu.int/rec/T-REC-H.264-202408-S/en)・[x264 r3108のflush処理](https://github.com/mirror/x264/blob/31e19f9/common/cabac.c#L154-L165)

Astraは既定x264 IDRで終端時のrangeとoffsetが315、RBSPの停止ビットが58722（0始まり）、後続が `00001` であることを確認しました。最終バイト `0x61` の1ビットだけを診断用コピーで `0x60` に変更した厳格モード対照でも、FFmpegの同じIDR画素に一致しました。実際の互換モードの試験は元のMP4を使います。従来の固定QP 18系列のP末尾 `0xe1` も、明示オプションで全3画像の画素を照合しました。 [Pスライスの独立末尾照合](h264-cabac-tail.md)

### 非参照Bの停止位置

`default_x264` の B は復号順で第3パケット（フレーム番号2、POC 2、`nal_ref_idc=0`）です。FFmpegの `trace_headers` でNALヘッダー込みのビット44〜47に開始前整列 `1111` を確認しました。CABACデータはNALのビット48、RBSPのビット40から始まります。9ビットの初期offsetは482、rangeは510です。

Astraは独立の整数算術リーダーで、純Vが選択したビン種別とコンテキスト状態を使い、元のRBSPを再読しました。全28,974ビン（regular 23,321、bypass 4,732、terminate 921）のカーソル、range、offsetが一致しました。最終マクロブロック直後はrange 300、offset 299で、終了ビンの閾値298に達しています。この判定で追加の入力は消費しません。停止ビットはRBSPのビット22,153（0始まり）、その後の22,154〜22,159は `000001` です。許容するのは最終バイト `0xc1` の最下位ビットです。 [ITU-T H.264 V15 §§7.3.2.10、9.3.3.2.4](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

独立に、FFmpegのH.264デコーダーで最終 `get_cabac_terminate` 後の入力位置を計測しました。16ビット版では `8 * (bytestream - bytestream_start) - 16 + ctz(low)` で、CABACデータ先頭基準で22,114ビット消費、全長22,120ビットと求まります。RBSP基準はヘッダーを含めて40ビットを加えます。末尾は停止ビット込みで `1000001` です。VCL NALは2,771バイト（ヘッダー込み、エミュレーション防止バイトなし）で、Annex Bへストリームコピーする前後とも SHA-256 は `3f507662960647bdc57f7e92ccae1e327ff3b594acaa76f786e34e4bbc31d7a4` でした。x264 r3108 のflush処理は符号化順カウンター2から値1を選び、観測された最下位ビットと一致します。 [FFmpeg 7.1.5のCABAC・スライス処理](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavcodec/h264_slice.c)・[x264 r3108のflush](https://github.com/mirror/x264/blob/31e19f9/common/cabac.c#L154-L165)・[x264の符号化順カウンター](https://github.com/mirror/x264/blob/31e19f9/encoder/encoder.c#L3218-L3228)

試験では未編集の `0xc1` を厳格モードで拒否し、互換モードで画素を照合します。互換モードも、別の整列ビットを立てた `0xc2`・`0xc3`、停止ビットを消した `0x81`、切断、追加ゼロワードを拒否します。停止ビットの位置が異なる既存の B 対照 `0x80 → 0x81` も拒否します。各拒否で参照とBの消費状態が保持されます。x264が立てる位置と同じ最下位ビットの偶発破損は、ビット列から区別できません。

### L0参照リスト変更と次の停止点

4画像を別に符号化すると、復号順はIDR（POC 0）、P（POC 6）、参照B（POC 2）、非参照B（POC 4）です。第3パケットは `nal_ref_idc=2`、`slice_type=6`、`frame_num=2` で、B用の既存6ビット整列例外を明示したとき全画素が一致します。第4パケットは `High AVC B requires one active reference per list` で停止します。3画像系列とはアンカーのパケットも異なります。生成物のSHA-256は3画像が `2ece01e73c187229ecd78623c258ddefe2b9f9efcd84aa6a2c17f1589a078662`、4画像が `098793a7a019132406b056cf550afb7924225be952d2c41df864af03c014e9f3` です。

入力開始位置を6画像分進めた別の8画像では、x264設定を変えずにIDR（POC 0）、P（POC 4）、非参照B（POC 2）、L0変更付きP（POC 10）まで復号しました。元の先頭4パケットの表示領域1,382,400、符号化領域1,413,120の全Y/Cb/CrサンプルがFFmpegと一致しました。このMP4のSHA-256は `872256b4ec5fdd086a876a33db5b41609920b6a0f91abcf8d37f9ea770a32526` です。

第4パケットのPは `frame_num=2`、`MaxPicNum=16` です。命令 `(0,0),(0,15),(0,0),3` で PicNum `[1,1,0]` を作ります。Astra の計測と純Vのトレースで、参照と各位置の使用量を照合しました。

| L0の位置 | PicNum | POC | 輝度予測 | 選択数（8×8換算） |
| --- | ---: | ---: | --- | ---: |
| 0 | 1 | 4 | 恒等 | 3,164 |
| 1 | 1 | 4 | オフセット −1 | 73 |
| 2 | 0 | 0 | 恒等 | 187 |

別の合成対照では、同じPヘッダーの差分コードを入れ替えて PicNum を `[1,0,0]` に変更しました。重み構文とCABACペイロードは同一です。元のPとの差はY/Cb/Crで5,067／1,420／1,354サンプルで、両方とも純VとFFmpegが一致しました。作業用の別対照では、同じ `[1,1,0]` を加算命令 `(1,14),(1,15),(1,14),3` で指定し、元のPと同じ全画素を確認しました。長期参照を指示したヘッダーとCABAC末尾の切断は拒否し、Bの消費状態とDPBを保持したまま元のPを再試行します。 [短期L0変更の範囲](h264-cabac-fourref.md#p-の短期-l0-リスト変更)

この8画像の次の停止点は、復号順第5パケットの参照B（`nal_ref_idc=2`、`frame_num=3`、POC 6）です。既定リストの有効参照は L0 が POC 4・0、L1 が POC 10 です。Astra のトレースでは L0 の2枠目を522個の8×8区画で使用し、MMCO 1（差分2）で PicNum 0 を除去します。停止ビット後の `001` は6ビットの例外範囲外です。MMCO 1 の対象を照合した後、現行の拒否は `High AVC B requires one active reference per list` です。現行の参照 B 経路は事前 DPB 2枚を要求するため、3枚のこのパケットはその範囲からも外れます。いずれの検査も確定済みの DPB を保持します。 [参照 B の実測範囲](h264-cabac-b.md)

```sh
au_dir="$(mktemp -d)"
python3 -B modules/media/testdata/avc_access_unit/generate.py "$au_dir"
for name in default_x264 default_x264_four default_x264_shifted reference_b; do
  ffmpeg -nostdin -loglevel info -i "$au_dir/$name.mp4" \
    -c:v copy -bsf:v trace_headers -f null -
done
NICO_AVC_ACCESS_UNIT_TESTDATA="$au_dir" \
  v -prod -cc gcc -d media_reference test modules/media/avc_access_unit_test.v
```

表示順の並べ替え、長期参照、参照 B の単一 MMCO 1 以外の適応マーキング、Bの参照リスト変更、複数スライスは対象外です。FFmpegとx264はオフラインで使用します。公開物はソース、試験、生成手順です。
