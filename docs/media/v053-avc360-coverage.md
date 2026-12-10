# ローカル360p AVCのx264末尾互換

固定対照は `dev/v0.5.3` の `4cddf31687bd3ea7c1560db8c1dbf80acb42d5f1`。FFmpeg 7.1.5とlibx264 r3108（`31e19f9`）で、640×360・25 fpsの合成16画像をHighプロファイル、CRF 23、1スレッドでエンコードしました。映像のアクセスユニットはエンコーダー出力のまま、ローカル分離HLSに格納しました。

## 変更前に止まった位置

全系列をアプリの `--local-split-vod-check` で再生しました。表の位置は別途同じネイティブサンプルを既定の純Vデコーダーに渡して特定した、復号順の0始まりの番号です。

| 素材・x264設定 | 最初に拒否した画像 | 拒否理由 |
| --- | ---: | --- |
| `testsrc2`、medium | 2 | CABAC末尾の非ゼロ整列 |
| `testsrc2`、fast | 2 | CABAC末尾の非ゼロ整列 |
| `testsrc`、medium | 0 | CABAC末尾の非ゼロ整列 |
| `testsrc2`、medium、`bframes=0` | 0 | CABAC末尾の非ゼロ整列 |
| `testsrc2`、medium、`b-pyramid=none` | 0 | CABAC末尾の非ゼロ整列 |
| `testsrc2`、medium、`slices=2` | 0 | 1アクセスユニットのスライス数が上限を超過 |

## 今回の範囲

ローカル分離HLSに限り、`--local-split-vod --x264-tail-compat` を指定すると、純Vデコーダーに既存の `allow_x264_cabac_padding_bit` を渡します。復号器の既定は厳格のままです。既存オプションが許すのは、終端ビンと停止ビットを検査した後、後続データのない最終バイトの最下位1ビットです。当時の実装ではBを6整列ビットに限定していました。[480pを含む後続の照合](v053-avc480-x264-tail.md)では、その制限を検証し直しています。その位置だけが反転した破損も区別できないため、利用者がローカル素材に対して明示する設定です。サイズ、参照数、NAL数、CABACビン枠、パスと保護指定の検査は従来どおりです。 [x264整列ビットの独立検証](https://github.com/sh4869221b/niconico-desktop-v/blob/c11682d42fcb498dfdcd823327bb00f4f79fd7f2/docs/media/h264-x264-verification.md)

追加で生成したmedium・`bframes=0:ref=1` の低遅延向けI/P 2系列は、固定対照・新しい既定経路とも最初の画像を拒否しました。明示オプションでは、動く `testsrc2` と `testsrc` の各16画像が最後まで再生され、RGBA・PTS・表示順がFFmpeg参照と一致しました。各30,720フレームのステレオPCMは1 LSB以内です。元のパケットとHLS内のDTS・PTSの相対時刻もFFprobeで照合しました。

明示オプション下で、余分なCABAC末尾データを付けた負例、一般設定のBを含む系列、2スライス系列の拒否を確認しました。既存の厳格な360p I/PおよびI/P/Bでは、25 fps・64画像と30 fps・48画像のRGBA・PTS・PCMを引き続き照合しました。25 fpsの既存系列は明示オプションでもトレースとPCMがバイト一致しました。外部参照、親への相対参照、暗号化指定、切り詰め、ディレクトリ、ハードリンクの6負例は両設定で同じエラーを返しました。Linuxのメディア単体試験25ファイル、アプリ単体試験5ファイルが合格し、通常と非対話診断の両ビルドが通りました。

## この検証時点で残った実装単位

- mediumの `bframes=0` で既存オプションを使うと、第4画像でPのL0参照数検査に止まりました。FFmpegのヘッダートレースでは、SPSの保持参照3枚に対し、スライスは同じ短期参照を含むL0の4枠を明示しています。 [後続の4枠の検証](v053-avc360-p-reference-slots.md) [ITU-T H.264 V16 §7.4.2.1、§7.4.3、§8.2.4.3.1](https://www.itu.int/rec/T-REC-H.264-202606-I/en)
- 既存の2スライス試作は、限定した2帯IDRを単一スライスPが参照するところまで検証済みです。今回の通常設定の2スライス系列には複数スライスのP/Bも含まれ、アプリの単一スライス検査で停止します。 [2スライスIDRの参照連鎖試験](https://github.com/sh4869221b/niconico-desktop-v/blob/b7474133a13d1d3e814dd972a674636d95f544d4/docs/media/h264-cabac-multislice-reference.md)

## 再現

[公式V 0.5.3の隔離セットアップ](../development.md)を使います。合成と参照にFFmpeg、比較にNumPyを使用します。`$old` は固定対照から同じ条件でビルドしたアプリです。

```sh
python3 -B tools/toolchain/development.py build --output "$out/app" -- -d local_vod_ci
python3 -B tests/standard_vod/x264_local_coverage.py "$out/app" "$out/coverage" --base "$old"
python3 -B tests/standard_vod/local_headless.py "$out/app" "$out/strict"
```

検証はLinuxの非対話アプリ経路です。Windows、表示デバイスや音声デバイスを使う再生、配信は未検証です。
