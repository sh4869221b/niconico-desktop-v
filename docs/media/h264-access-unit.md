# H.264アクセスユニットのSEI、AUD、CABAC末尾

AVCCサンプルの1・2・4バイト長フィールドを読み、サンプル全体の並びを検証してから元のVCL NALを復号します。現在の表現は、先頭に任意のAUD 1個、その後に任意のSEI、最後にIDR・P・対応範囲内の非参照Bの単一スライスです。AUDのNALヘッダーとRBSP末尾を検証し、`primary_pic_type` がその画像種別を許可することを確認します。パラメータセットは引き続きavcCから読みます。インバンドSPS/PPS、複数VCL、VCL後のNALは拒否します。 [ITU-T H.264 V15 §§7.4.1.1、7.4.1.2.3、7.4.2.4、Table 7-5](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

SEIはtype 5の `user_data_unregistered` のみ扱います。メッセージの型とサイズの拡張、エミュレーション防止バイト、サイズ範囲、16バイト以上のUUID領域、独立した末尾 `0x80` を検査します。UUIDと残りのデータは復号結果に含めません。タイミング、バッファリング期間、リカバリーポイント、登録済みユーザーデータ、その他のSEIは明示的に拒否します。上限はサンプル4 MiB、NAL 32個、SEIメッセージ64個、SEIのNALヘッダーを除くエスケープ解除前の合計64 KiBです。 [ITU-T H.264 V15 §§7.3.2.3、7.3.2.3.1、D.1.7](https://www.itu.int/rec/T-REC-H.264-202408-S/en)

## ネイティブ入力の照合

FFmpeg 7.1.5とlibx264 r3108（`31e19f9`）で、合成 `testsrc2` 640×360・30 fpsを直接fMP4へ出力します。エンコーダ出力のパケットそのままで復号します。

| 系列 | 照合結果 |
| --- | --- |
| `native_sei` | High、`veryfast`、固定QP 18、単一参照、Bなし。最初のサンプルに559バイトのtype 5 SEIとIDRがあります。既定の厳格モードでIDRとPの表示691,200サンプル・符号化領域706,560サンプルがFFmpegと完全一致しました。別の対照で規格に従ったAUDだけを先頭に追加し、同じ画素を確認しました。 |
| `default_x264` | x264の既定設定です。先頭のSEIを検証した後、既定モードはIDRのCABAC末尾を拒否します。明示した互換モードでは、復号順のIDRとPの表示691,200サンプル・符号化領域706,560サンプルがFFmpegと完全一致しました。FFmpegの表示順はIDR・B・Pなので、0番と2番を照合しています。第3パケットは非参照Bで、`High AVC CABAC B macroblock type is outside explicit 16x16 at macroblock 5` で拒否します。[B の対応範囲](h264-cabac-b.md) を参照してください。 |

破損対照は不正長、過大な型・サイズ拡張、SEIのエスケープ、短いUUID、末尾不正、SEIの予算、AUD順序、複数VCL、未対応SEIを検証します。表示タイミングSEIで失敗したPの後は、同じデコーダーで元のPを復号して参照を照合します。

## CABAC末尾の明示オプション

`new_avc_decoder` は厳格なCABAC末尾検証を使用します。`new_avc_decoder_with_options` で `AvcDecoderOptions{allow_x264_cabac_padding_bit: true}` を指定した場合に限り、圧縮CABAC IDR/Pの終端ビンと停止ビットを検証した後、RBSP最終バイトの残りの整列ビットが `00…01` の形なら受理します。最下位ビットの後に追加のRBSPバイトがある場合はこの例外を適用しません。I_PCMの再始動後は厳格に検証します。SEIの内容による自動切り替えはありません。 [ITU-T H.264 V15 §§7.3.2.10、9.3.3.2.4](https://www.itu.int/rec/T-REC-H.264-202408-S/en)・[x264 r3108のflush処理](https://github.com/mirror/x264/blob/31e19f9/common/cabac.c#L154-L165)

Astraは既定x264 IDRで終端時のrangeとoffsetが315、RBSPの停止ビットが58722（0始まり）、後続が `00001` であることを確認しました。最終バイト `0x61` の1ビットだけを診断用コピーで `0x60` に変更した厳格モード対照でも、FFmpegの同じIDR画素に一致しました。実際の互換モードの試験は元のMP4を使います。従来の固定QP 18系列のP末尾 `0xe1` も、明示オプションで全3画像の画素を照合しました。 [Pスライスの独立末尾照合](h264-cabac-tail.md)

互換モードでも、別の整列ビット、停止条件、追加のゼロワードを伴う例外パターンを拒否します。元のx264整列ビットと同じ場所の1ビット破損はビット列から区別できません。Astraがこの限界と、パーサー・互換条件の実装を独立に確認しました。

```sh
au_dir="$(mktemp -d)"
python3 -B modules/media/testdata/avc_access_unit/generate.py "$au_dir"
ffmpeg -nostdin -loglevel info -i "$au_dir/default_x264.mp4" \
  -c:v copy -bsf:v trace_headers -f null -
NICO_AVC_ACCESS_UNIT_TESTDATA="$au_dir" \
  v -prod -cc gcc -d media_reference test modules/media/avc_access_unit_test.v
```

表示順の並べ替え、長期参照、適応マーキング、参照リスト変更、複数スライスは対象外です。FFmpegとx264はオフラインで使用します。公開物はソース、試験、生成手順です。
