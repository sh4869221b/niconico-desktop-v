# V 0.5.3 アプリの AVC 逆変換

固定対照は `dev/v0.5.3` の `028bd32472b77dbf3b69fa9a06e3ebf526c51eda`。未取り込みだった `bfa883c68b3175dcb52f1e8cff8dd38f53e73d75` から、DCのみの4×4逆変換とその境界試験を取り込みました。ACがある場合は既存の2パスを通ります。DCだけの場合も、逆変換途中と丸め前の範囲を保ち、負値、丸め境界、範囲外のエラー、ACとの併用を試験しました。 [元の最適化差分](https://github.com/sh4869221b/niconico-desktop-v/commit/bfa883c68b3175dcb52f1e8cff8dd38f53e73d75)

アプリには整数画素予測の行コピーと V 0.5.3 の参照マーキング既定値の互換修正がすでにあります。整数予測の矩形検査をまとめる `df1de1e` と、CABAC のビット補充をまとめる `79550da` は、アプリの入力境界で個別に比較できる後続候補です。CABAC を移す場合は、現行の bin 枠と終端処理を保って補充関数と2か所の呼び出しを対象にします。

別枝の2スライス実験では、上下2帯の360p IDRから単一スライスPへの参照と帯内フィルターが限定検証済みです。アプリのアクセスユニット検査はVCLを1個に制限します。複数スライスの採用には、アプリ入口で同じスライス境界・参照確定・拒否を検証する別の変更が必要です。 [2スライスの帯内フィルターの検証](https://github.com/sh4869221b/niconico-desktop-v/blob/0768ed9062a4ddbf169d01cfca1fdd6e3c13a2ec/docs/media/h264-cabac-multislice-filter.md)

## 照合

公式 V 0.5.3 `c53fad065b549fcb50406f59aeea1b1c320541af` と、アプリが固定する公式 UI `1042ba31b0d4b07eca0b221f58bcc5940a2307f8` に既存パッチを適用しました。Linux x64のGCC 14.2.0とFFmpeg 7.1.5を使用しました。ビルドごとにキャッシュを分けました。

- メディア試験は固定対照・候補とも25ファイルが合格しました。360pのネイティブ12画像と、動くイントラMBを含む13画像で表示面・符号化面を FFmpeg と照合し、破損後の再試行を確認しました。
- アプリの `--local-split-vod-check` に同一の合成360p HLSを渡し、25 fps・64画像と30 fps・48画像でRGBA・PTS・表示順が一致しました。PCMはFFmpegと1 LSB以内でした。外部URI、親ディレクトリ参照、暗号化指定、打ち切り、ディレクトリとハードリンクの各入力を両版で拒否しました。
- アプリと同じGCCフラグの標準VODプローブでは、動画48パケットと音声75パケットのDTS・PTS・長さ、動画16,588,800バイトのYUVをFFmpegと照合しました。ストリーム、シーク、形式・境界入力の拒否を両版で検証しました。
- 360pの104画像をdemuxし、DTS・PTS・表示順を FFprobe と照合しました。上限を超えるネイティブ720p・1080pと、360pの上下2スライスIDRは両版とも拒否しました。アプリのHigh CABAC上限は40×23マクロブロックです。

## 360p の計測

Linuxのアプリ現行条件 `-prod -cc gcc -cflags '-fno-lto' -d demo_audio` で比較しました。アプリの非対話入口に必要な `-d local_vod_ci` は両版に付けました。CPU 0 に固定し、固定対照同士と変更前後の組を交互に取り、毎組実行順を交代しました。単体復号は同じフラグでコンパイルして、読み込みとdemuxを終えてから計時しました。`-nocache` は前の単一C翻訳単位の診断で扱った別条件です。 [前回のコンパイラ性能診断](https://github.com/sh4869221b/niconico-desktop-v/blob/5d3d0a84fce692e4081710e0e31ac7736e4e4feb/docs/media/v053-decoder-profile.md)

| 360p単体復号 | 系列の実時間中央値 ms | フレームp95中央値 ms | 5組の実時間差 |
| --- | ---: | ---: | ---: |
| `motion_360p` 12画像 | 87.84 → 68.34 | 31.99 → 19.86 | −51.3〜−13.5% |
| `ordinary_p_intra_360p` 13画像 | 195.65 → 174.33 | 39.63 → 23.26 | −14.7〜−2.3% |

固定対照同士での実時間差は12画像が−3.1〜+83.6%、13画像が−3.3〜+7.8%でした。12画像の外れ値を含め、固定対照のばらつきは残しています。両系列ともスレッドCPU時間も変更前後の全組で減少しました。

| アプリの非対話経路 | プロセス実時間中央値 ms | 固定対照同士の実時間差 | 変更前後の実時間差 |
| --- | ---: | ---: | ---: |
| 25 fps・64画像 | 1,703.91 → 1,670.99 | −10.1〜+9.7% | −8.5〜+4.5% |
| 30 fps・48画像 | 1,358.98 → 1,239.41 | −5.5〜+5.9% | −10.7〜−0.4% |

各5組です。25 fps の差は同一バイナリのばらつきの範囲でした。30 fps は全組で短縮しました。計測にはローカルHLSの読み込み、復号、RGBA・PCMの診断出力を含みます。

## 再現

[隔離セットアップ](../development.md) に従い、固定対照と候補を別作業ツリー・別キャッシュでビルドします。各コマンドは対象作業ツリーで実行します。`toolchain` と `out` は各版の隔離先です。

```bash
tool=tools/toolchain/development.py
python3 -B modules/media/testdata/avc_cabac_360p/generate.py "$out/motion"
python3 -B modules/media/testdata/avc_cabac_p_intra/generate.py "$out/ordinary"
export NICO_AVC_CABAC_360P_TESTDATA="$out/motion"
export NICO_AVC_CABAC_P_INTRA_TESTDATA="$out/ordinary"
python3 -B "$tool" --root "$toolchain" v -- -cc gcc -d media_reference test modules/media
python3 -B "$tool" --root "$toolchain" build --output "$out/app" -- -d local_vod_ci
python3 -B "$tool" --root "$toolchain" v -- -prod -cc gcc -cflags '-fno-lto' -o "$out/probe" tests/standard_vod/probe
python3 -B tests/standard_vod/verify.py --stream "$out/probe"
python3 -B tests/standard_vod/verify_seek.py "$out/probe"
python3 -B tests/standard_vod/verify_formats.py "$out/probe"
python3 -B tests/standard_vod/local_headless.py "$out/app" "$out/headless"
```

比較時は同じ生成済みmasterを両方のアプリに渡し、PCMとトレースの出力先だけを分けます。例は `taskset -c 0 /usr/bin/time -f '%e %U %S' "$out/app" --local-split-vod-check "$master" "$out/timed.f32le"` です。再利用した単体計測器では、画素寸法を640×360に設定し、現行の `AvcDecoderOptions{}` で起動して出力のPTSを照合します。 [単体計測器](https://github.com/sh4869221b/niconico-desktop-v/blob/5d3d0a84fce692e4081710e0e31ac7736e4e4feb/modules/media/testdata/avc_cabac_1080p/bench.v)

今回のアプリ比較は Linux の非対話経路です。Windowsでの再生速度、画面表示・音声デバイスを含む再生、実配信は未検証です。
