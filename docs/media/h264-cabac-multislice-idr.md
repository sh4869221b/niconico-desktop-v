# 360p High CABAC の2スライスIDRプローブ

固定対照は `79550dabd8466f25bf6a4e82ca2a1f783ac43b9b` です。プログレッシブ、8ビット4:2:0のHigh CABACで、符号化640×368、下端8画素のクロップを持つ640×360表示のトラックを対象にしました。`new_avc_decoder_with_options` で `allow_cabac_360p_two_slice_idr: true` を指定した場合に限り、短期参照のIDRを構成する連続2本のVCL NALを受理します。通常のコンストラクターと既定オプションは1本のスライスを要求します。このプローブを指定して寸法・符号化条件が合わないトラックを開くと拒否されます。

## 検証した境界

- 1本目の `first_mb_in_slice` は0、2本目は画像内のマクロブロック行の先頭です。各スライスは幅全体をラスタ順でカバーします。PPS、`frame_num=0`、IDRの種類、`idr_pic_id`、POC構文、`no_output_of_prior_pics_flag` を検証し、長期参照を拒否します。 [ITU-T H.264 V16 §§7.4.1.2.4–5、7.4.3](https://www.itu.int/rec/T-REC-H.264-202606-I/en)
- 各スライスを独立した横帯として復号し、CABAC算術状態・文脈、前のQP差分、内部のイントラ予測モードと境界画素を帯ごとに初期化します。2本目の上端に1本目の画素は供給しません。同じ帯内の復号済み近傍は利用できます。両スライスとも `disable_deblocking_filter_idc=1` を要求します。 [ITU-T H.264 V16 §§6.4.8、7.4.5、8.3、8.7、9.3.1](https://www.itu.int/rec/T-REC-H.264-202606-I/en)
- Nを2本のエスケープ済みVCL NALのバイト合計として `floor(32*N/3)+96*920` を画像全体に1回だけ割り当て、使い残したビン数を2本目に渡します。AVCC長、メタデータ、フィラーから追加ビンは生じません。入力全体は4 MiB、NAL数は32までです。各帯の最後のマクロブロックまでにCABAC終端を照合し、各NALの整列と末尾を独立して厳格に検査します。既存のx264整列互換と高密度IDRの追加枠は、2スライスIDRには適用しません。 [ITU-T H.264 V16 §§7.4.2.10、9.3.3.2.4](https://www.itu.int/rec/T-REC-H.264-202606-I/en)
- 両帯の検証後に符号化面を連結し、通常の参照更新を1回行います。表示用のクロップはその時点で行います。Astraは画像識別、各帯の近傍、個別のCABAC終端、共有ビン予算、参照コミットの位置を独立確認しました。

## 未編集の自作入力

FFmpeg 7.1.5、x264 r3108、同じ `testsrc2` 640×360／30 fpsを各8画像生成しました。IDR系列では`keyint=30`で全画像をIDRに強制し、再生成した4ファイルのMP4がバイト一致しました。各VCL NALの開始アドレスをMP4内の各パケットとFFmpegの `trace_headers` で確認しました。2スライスは0と480から始まる12行・11行の横帯です。FFprobeのタイムスケールは15,360で、入力DTS・PTSと表示順を比較しました。

| 系列 | 各画像のVCL | 既定 | 2スライスプローブ |
| --- | ---: | --- | --- |
| `single_idr` | 1 | 4/8、全画素一致 | 既存1スライス経路 |
| `two_idr` | 2 | 0/8、2本目を拒否 | 2/8、全画素一致 |
| `two_ipb` | 2 | 2本目を拒否する既定条件 | 0/8。先頭IDRはフィルター有効、後続は複数スライスのP/B |
| `single_ip` | 1 | 先頭IDRと次のPを照合 | 破損IDR後に同じPの全画素と参照状態を照合 |

`two_idr` で受理したのは0始まりの1番・3番（PTS 512、1536）です。その符号化面640×368と表示面640×360のY、Cb、CrをFFmpegの該当画像と比較し、差は0サンプルでした。同じPTSの1スライス版と比較すると表示面に2,726、3,537サンプルの差があり、各版をそれぞれの参照と比較しています。対象2画像の通常ビン上限は220,576と222,965です。残る6画像は `nonzero codec alignment padding` で拒否し、既存のx264最終整列と高密度枠のオプションを併用しても同じ拒否を確認しました。

第2スライスの開始重複、行途中、実際の終端より早い行境界、異なるIDR識別子、切り詰め、3本目、途中のフィラー、NAL数と入力長の超過、非同期サンプルを拒否しました。実際に消費したビンより1少ない共有枠では、1本目が完了し2本目で枠を使い切ることを確認しました。破損置換IDRの拒否後も、未編集の1スライスPが旧参照を消費し、FFmpegおよび無傷のデコーダーと全画素が一致しました。その後の有効な2スライスIDRの再試行も照合しました。

同じ2スライスIDRを参照するネイティブの後続1スライスPは [参照試験](h264-cabac-multislice-reference.md) で照合しました。`disable_deblocking_filter_idc=2` の2スライスIDRは [帯内フィルター試験](h264-cabac-multislice-filter.md) で照合しました。複数スライスP/B、任意スライス順・行途中・3本以上、`idc=0` の共有境界は未検証です。 [ITU-T H.264 V16 §§7.4.3、8.7](https://www.itu.int/rec/T-REC-H.264-202606-I/en)

## 再現

```sh
fixtures="$(mktemp -d)"
python3 -B modules/media/testdata/avc_cabac_multislice/generate.py "$fixtures"
sha256sum "$fixtures/"*.mp4
NICO_AVC_CABAC_MULTISLICE_TESTDATA="$fixtures" \
  v -prod -cc gcc test -run-only '*two_slice*' modules/media/avc_access_unit_test.v
ffmpeg -hide_banner -i "$fixtures/two_idr.mp4" -map 0:v:0 -c:v copy \
  -bsf:v trace_headers -f null -
```

Vはアプリと同じ0.5.2 `7647ce1` です。Linux既定・最適化・UBSanの各19試験ファイルが合格しました。Windows x64はアクセスユニット試験のMinGWクロスリンクまで確認しました。Vが生成したWindows標準ライブラリの宣言に警告が出ました。素材と参照の生成・照合にだけFFmpegを使用しました。
