# ネイティブ 360p 合成プレイヤーの検証

公式スナップショット検索の `b9833c6` に、純粋 V の High CABAC デコーダー履歴 `80c11a6` を統合しました。通常の公開画面では動画 ID と公式共有 URL からメタデータを取得できます。公開動画の再生は未対応と表示します。 [公開サービスの対応範囲](../public-service-contract.md)

`-d demo_360p` を付けた検証ビルドでは、`--fixture` の A/V デモが 640×360、30 fps の12フレームを再生します。同じ合成映像に異なる左右の正弦波を付け、AAC-LC 48 kHz と 44.1 kHz の2種類を用意しました。映像は8ビット 4:2:0、単一スライス、単一参照の IDR/P です。640×368 の符号化画像を復号し、下端8行を除いた 640×360 を表示します。デフォルトの `--fixture` は従来の 64×48 素材を使います。 [CABAC の実装範囲](h264-cabac.md)

埋め込み素材は、Python が作る画素と正弦波だけから生成しました。動画は `libx264` で符号化し、映像の各アクセスユニットをバイト同一のまま AAC と fMP4 に多重化しました。生成器は多重化前後のパケットの SHA-256 を比較します。FFmpeg と ffprobe は合成素材の生成と参照比較に使います。プレイヤーは V で HLS、fMP4、AVC、AAC を処理し、既存の描画・音声出力を使います。

## 再現

固定の V 0.5.2 と公式 UI を取得し、リポジトリのルートで実行します。`NICONICO_UI_FONT` はローカルの日本語フォントを指します。 [CI のツールチェーン](../ci-smoke.md)

```sh
reference=$(mktemp -d)
python3 -B modules/media/testdata/avc_cabac_360p/generate.py "$reference"
NICO_AVC_CABAC_360P_TESTDATA="$reference" v -cc gcc modules/media/avc_cabac_360p_test.v
v -cc gcc -d demo_360p -path "$PWD/modules|@vlib|@vmodules" cmd/niconico-desktop-v/player_test.v
v -cc gcc -d demo_audio -d demo_360p -path "$PWD/modules|@vlib|@vmodules" -o "$reference/niconico-v" cmd/niconico-desktop-v
"$reference/niconico-v" --fixture
```

ローカル用の素材を別ディレクトリに再生成するには `python3 -B cmd/niconico-desktop-v/fixtures/generate_360p.py "$reference/mux"` を使います。生成環境は FFmpeg 7.1.5 と libx264 r3108 です。V のデコーダーテストは12枚の表示領域と符号化領域を参照 Y′CbCr と比較し、プレイヤーテストは実際にアップロードする RGBA の先頭・途中・末尾を比較します。各合成 HLS は1本の映像トラックと1本のステレオ音声トラックで構成されます。一般動画の AVC プロファイルや参照構造、公開配信の取得、Windows 実機での再生はこの検証の範囲外です。

## 2秒のネイティブ x264 プレビュー

`-d demo_native_preview` の合成ビルドでは、`--fixture` の A/V デモが通常の合成 `testsrc2` の連続60フレームを再生します。640×360、30 fps、High CABAC の単一 GOP で、1枚目の IDR と単一参照の P 59枚を使います。すべての隣接フレームに画素の変化があります。AAC-LC は44.1／48 kHzのステレオです。0.4秒の検証素材は `-d demo_360p` で使えます。

FFmpeg 7.1.5 と stock libx264 r3108 の `veryfast`、固定基準 QP 18、選定したフレーム別 QP で一度に符号化します。映像入力は FFmpeg から得たフレーム順を保ち、符号化後の VCL をバイト単位で保持します。SPS/PPS は `avcC`、映像と AAC は単一の合成 fMP4 HLS へ格納します。B、重み付き P、複数参照の追加はこの検証に含みません。固定 QP 18 の対照には厳格な CABAC 末尾検査で拒否される画像があります。 [固定 QP の末尾検証](h264-cabac-tail.md)

```sh
reference=$(mktemp -d)
python3 -B cmd/niconico-desktop-v/fixtures/generate_native_preview.py "$reference/mux" \
  --references "$reference/reference"
v -cc gcc modules/media/avc_cabac_preview_test.v
v -cc gcc -d demo_audio -d demo_native_preview -path "$PWD/modules|@vlib|@vmodules" \
  cmd/niconico-desktop-v/player_test.v
v -cc gcc -d demo_audio -d demo_native_preview -path "$PWD/modules|@vlib|@vmodules" \
  -o "$reference/niconico-v" cmd/niconico-desktop-v
"$reference/niconico-v" --fixture
```

テストは表示用640×360の Y′CbCr、符号化参照640×368、GUI に渡す RGBA を60枚すべて比較します。映像の DTS と PTS は 0〜59 の 1/30 秒刻みで、末尾は2秒です。両レートとも音声の PTS は0から始まり、AAC の先頭フレームを含めて各チャネル89,224または97,024サンプルです。合成プレイヤーは再生開始前に60枚の RGBA を保持します。公開動画は公式スナップショットから詳細を取得し、再生は未対応と表示します。 [公開サービスの範囲](../public-service-contract.md)

## 短期参照2枚のプレビュー

`-d demo_multiref` は、`b9b612a` の stock x264 r3108 で符号化した640×360／30 fpsの `wrap` と `weighted` を、1本の映像とステレオ AAC を持つ fMP4 HLS に多重化します。映像 DTS・PTS は0から1/30秒刻みです。元の VCL と多重化後の全パケットのハッシュを比較します。 [参照選択と元素材](h264-cabac-multiref.md)

| `--fixture` の項目 | 映像 | AAC（各チャネル） |
| --- | --- | --- |
| 48 kHz `wrap` | 18枚、0.600秒。P2・P3 が2枚前を使用し、4ビットの `frame_num` が折り返す。P4〜P17 は元から全スキップ。 | 29,824サンプル。最終パケットの有効長128。 |
| 44.1 kHz `weighted` | 4枚、約0.133秒。P2 が両参照を選び、明示重みを使用。P3 は元から全スキップ。 | 6,904サンプル。最終パケットの有効長760。 |

両素材とも POC type 2 です。POC type 0 は別の構文対照で検証します。両レートとも AAC の先頭1,024サンプルを保持して PTS 0 から再生します。GUI テストは全画素と音声の長さを照合します。長めの操作確認には、単一参照の2秒素材を使います。 [POC type 0 の範囲](h264-poc0.md)

```sh
reference=$(mktemp -d)
python3 -B cmd/niconico-desktop-v/fixtures/generate_multiref.py "$reference/mux" \
  --references "$reference/reference"
v -cc gcc modules/media/avc_cabac_preview_test.v
v -cc gcc -d demo_audio -d demo_multiref -path "$PWD/modules|@vlib|@vmodules" \
  cmd/niconico-desktop-v/player_test.v
v -cc gcc -d demo_audio -d demo_multiref -path "$PWD/modules|@vlib|@vmodules" \
  -o "$reference/niconico-v" cmd/niconico-desktop-v
"$reference/niconico-v" --fixture
```

## 短期参照4枚とネイティブAUDの3.2秒素材

`-d demo_fourref` の検証ビルドでは、`--fixture` の両A/Vデモが640×360・30 fpsの96画像を再生します。単一の stock x264 r3108 の符号化で、同じ合成画素の構成を32画像ずつ3回入力し、各区間の先頭にIDRを生成します。先行7画像はIDR境界で切り、採用した96画像は連続した30 fpsのままです。ジェネレーターは多重化前後のAUD・VCLと、各GOPの最初の17枚のPが短期参照4枚を独立検証した素材と同一であることを照合します。各GOPのP4が4枚すべてを使用し、P5は元のIDRを退役させた後に保持中の最古のP1を参照します。各GOPでは6種類の画素が現れ、末尾26枚は同じ復元画素を入力した区間です。 [参照の独立照合](h264-cabac-fourref.md)

映像とAACはともにPTS 0から始まります。音声は44.1 kHzで142,144、48 kHzで154,624サンプルを各チャネルに持ちます。復号済みRGBAを保持する合成プレイヤーでは、シークで表示画像を選び直して音声を指定時刻から再開します。テストは別途、各IDRでデコーダーが参照を初期化することと、各GOP内で参照が4枚に達して古い順に退役することを検証します。

Linux の仮想ディスプレイとペース制御した ALSA FIFO では、各レートを1回ずつ通し再生しました。全96画像を順に表示し、デコード済みPCMとFIFO出力の照合で途中の無音挿入や欠落はありませんでした。FFmpeg の独立AAC参照との差は最大1 LSBでした。48 kHz で一時停止して前後にシークし、0始まりの画像番号69と2および再開から5,120ステレオフレームをそれぞれ照合しました。3.2秒の実測は再生開始前に画像を展開するこの合成モードの結果です。

```sh
reference=$(mktemp -d)
python3 -B cmd/niconico-desktop-v/fixtures/generate_fourref.py "$reference/mux" \
  --references "$reference/reference"
v -cc gcc modules/media/avc_cabac_preview_test.v
v -cc gcc -d demo_audio -d demo_fourref -path "$PWD/modules|@vlib|@vmodules" \
  cmd/niconico-desktop-v/player_test.v
v -cc gcc -d demo_audio -d demo_fourref -path "$PWD/modules|@vlib|@vmodules" \
  -o "$reference/niconico-v" cmd/niconico-desktop-v
"$reference/niconico-v" --fixture
```

アプリは既定の厳格なCABAC検査を使います。x264末尾ビットの互換オプションは合成デコーダー診断で明示する場合に限り、該当ビットの値が同じ破損と生成結果は区別できません。3.2秒の素材には全アクセスユニットにネイティブAUDがあり、SEI type 5は別のネイティブ合成素材で検証します。この3.2秒素材はI/Pの検証です。非参照Bの表示順は次節の4画像で検証します。配信ストリームの取得と再生は未対応です。Windowsホストでの検証は非対話テストとx64ビルドを対象にし、Windows実機の画面・音声は未検証です。 [アクセスユニットの範囲](h264-access-unit.md)・[公開サービスの範囲](../public-service-contract.md)

## 非参照Bを含む4画像の表示順

`-d demo_b_preview` の合成素材は、640×360・30 fpsの `IDR → P → B → P` とステレオAACです。44.1 kHz では `residual-b-8x8`、48 kHz では `residual-b-qp` の未編集x264パケットを使います。多重化前後で映像パケットのSHA-256を照合します。MP4の `trun` v1で符号付きの合成オフセットを記録するので、ファイル内のDTSは `0, 1, 2, 3`、PTSは `0, 2, 1, 3` の1/30秒単位です。映像と音声の先頭PTSはともに0です。映像は約0.133秒で、音声は先頭のAACプライミングを含めて各チャネル6,904または7,424サンプルです。 [残差付き非参照Bの素材と照合](h264-cabac-b.md)

参照 B とそれを使う後続 B は `-d demo_reference_b` の合成デモで確認できます。 [参照 B の表示順、シーク、仮想音声出力](player-reference-b.md)

合成プレイヤーはトラックごとのDTSの連続性を確認し、フラグメントに記録された順序で復号します。すべてのサンプルを読み終えた後、画像だけをPTS順に並べ、両トラックに共通の再生開始点にそろえます。表示は `IDR → B → P → P` です。シークは現在のクリップのPTSから画像を選び直し、音声は新しい世代としてその時刻から再開します。画像のPTS区間に隙間があれば直前の画像を保持します。音声のほうが長い場合は、最後の画像を保持して音声末尾まで再生します。

先読みの上限は128画像（640×360 RGBAなら112.5 MiB）、48 kHzステレオ8秒相当のPCM、共通の再生時間8秒です。タイムスタンプの算術範囲を検査し、重なる表示区間を拒否します。`tfdt` v1により32ビットを越える連続DTSは扱い、v0の値がゼロに戻る場合は不連続として拒否します。編集リスト `edts` の対応範囲は従来どおりです。変換済み画像を保持する合成モードの検証であり、リアルタイムのストリーム並べ替え、編集リスト、参照B、Bの暗黙重み付き双予測、実配信の取得・再生は対象外です。

```sh
reference=$(mktemp -d)
python3 -B cmd/niconico-desktop-v/fixtures/generate_b_preview.py "$reference/mux" \
  --references "$reference/reference"
v -cc gcc -d demo_audio -d demo_b_preview -path "$PWD/modules|@vlib|@vmodules" \
  cmd/niconico-desktop-v/player_test.v
v -cc gcc -d demo_audio -d demo_b_preview -path "$PWD/modules|@vlib|@vmodules" \
  -o "$reference/niconico-v" cmd/niconico-desktop-v
"$reference/niconico-v" --fixture
```
