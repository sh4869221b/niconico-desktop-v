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
