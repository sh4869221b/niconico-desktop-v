# 参照 B と後続 B のプレイヤー検証

`-d demo_reference_b` を付けると、`--fixture` の合成 A/V デモで参照 B と、それを使う後続の非参照 B が再生されます。アプリ基点は `54902ee242ee70988c116cccdbe76b69709a37cd`、参照 B と単一 MMCO 1 の復号器は公開済み `f712cc1ddc061ccee8cd45f902dd5d26b4251bb1` までです。

## 元の AVC サンプルと表示順

合成素材 `reference_b.mp4` の SHA-256 は `df0803c9dae6a8436d5ba0000ef11364f3a2b129894c1c94d4ea96b759135563` です。44.1 kHz と 48 kHz のステレオ AAC を別々に多重化しました。V の試験は元の4個の AVCC パケットと `avcC` の SHA-256 を照合します。映像の再符号化や NAL ヘッダーの変更はありません。

| 復号順 | 画像 | DTS | PTS | POC |
| ---: | --- | ---: | ---: | ---: |
| 0 | IDR | 0 | 0 | 0 |
| 1 | 未来の P | 1 | 3 | 6 |
| 2 | 参照 B | 2 | 1 | 2 |
| 3 | 参照 B を使う非参照 B | 3 | 2 | 4 |

DTS と PTS は 1/30 秒です。アプリは復号順のまま参照状態を更新して RGBA に変換し、完成した表示リストだけを PTS 順に並べます。既存のシーク経路で表示リストの先頭から選び直します。V の試験は両方の B の PTS 境界への後方シークと、独立に生成した RGBA ハッシュを2音声レートで照合します。

下流 B が参照 B を使っていることは、公開済みデコーダー試験で別途確認します。L0 の画素を IDR に差し替えた対照では、後続 B の Y/Cb/Cr が16,656／5,029／5,013サンプル変わります。同じ試験の単一 MMCO 1 はマーキングを変更した別素材で検証し、元の4パケットを使う再生素材ではスライディングウィンドウを使います。 [参照 B と MMCO 1 の合成対照](h264-cabac-b.md)

このデモの表示 RGBA は4枚で3,686,400バイトです。ステレオ PCM は44.1 kHz で6,904フレーム（27,616バイト）、48 kHz で7,424フレーム（29,696バイト）です。音声にはAACプライミングの1,024フレームが含まれます。既存の128枚、8秒の制限に収まります。DPB、GPU画像、一時領域、アロケーターを含めたプロセス全体のメモリは、これらのペイロードサイズとは別です。

## 再現手順

V は `7647ce1c6fad63b5578bc07883139906de74b2f8`、公式 `vlang/ui` は `2f6fd14e67cf3da8cae1dff162493b762ffc8289` を使用します。FFmpeg 7.1.5 と x264 はオフラインでの合成素材生成と比較に使用します。

```sh
ref_dir="$(mktemp -d)"
python3 -B modules/media/testdata/avc_access_unit/generate.py "$ref_dir"
python3 -B cmd/niconico-desktop-v/fixtures/generate_reference_b.py --references "$ref_dir"
NICO_AVC_ACCESS_UNIT_TESTDATA="$ref_dir" v -cc gcc -d media_reference test modules/media/avc_access_unit_test.v

module_path="$PWD/modules|@vlib|@vmodules"
v -cc gcc -d demo_audio -d demo_reference_b -path "$module_path" cmd/niconico-desktop-v/player_test.v
v -cc gcc -d demo_audio -d demo_reference_b -path "$module_path" -o /tmp/reference-b-player cmd/niconico-desktop-v
```

仮想 ALSA の検証では、Linux の X11 または Xvfb で合成の2レートを順に再生します。ペース制御した null デバイスとファイル出力を使い、受理された全 PCM を記録します。プレイヤー試験は実際の float32 ステレオ出力を純 V で復号した全サンプルと照合します。照合では先頭と末尾のデバイス無音を区別し、途中の欠落、挿入、サンプルの違いはいずれも失敗とします。

```sh
python3 -B tests/audio_gap/capture_reference_b.py --binary /tmp/reference-b-player \
  --font /path/to/NotoSansCJKjp-Regular.otf --output /tmp/reference-b-out
NICO_REFERENCE_B_PCM_DIR=/tmp/reference-b-out v -cc gcc -d demo_audio \
  -d demo_reference_b -path "$module_path" cmd/niconico-desktop-v/player_test.v
```

## Linux での確認

V 0.5.2 と GCC 14.2.0 で、合成 AVC 参照素材を有効にしたメディア試験を含む32テストファイルが成功しました。Xvfb では両レートを最後まで再生し、シークバーを使って後続 B、参照 B の順に戻して対応する画像を確認しました。表示画像の元になる4枚の RGBA は FFmpeg の参照 YUV から独立に計算した表示順のバイト列と一致しました。

仮想 ALSA が受理した全11周期（44.1 kHz）と全13周期（48 kHz）を検証しました。実データの6,904／7,424フレームは予想した順序で全バイトが一致しました。先頭の無音は1／2周期、末尾は両方とも3周期で、PCM 本体に途中の無音挿入や欠落はありませんでした。Windows x64 は MinGW-w64 でクロスビルドし、PE32+ x86-64 を確認しました。
