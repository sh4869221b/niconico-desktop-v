# V 0.5.3 の Windows D3D11 表示検証

基点は `ae40d29e7ebfd30c9a67d9a31ea96bf34559fe97`。従来の診断では、V 0.5.3 はウィンドウの起動とキャンバス提出を記録し、合成後の画面マーカーは検出できなかった。V 0.5.3 の `gg.render` は CPU 側の行列を列ベクトル4本として渡す。HLSL の `float4x4` コンストラクターでは同じ4本が行になる。位置・テクスチャ座標の両方でベクトルを `mul` の左に置き、CPU 側の意図した列ベクトル変換と一致させる。 [公開前の診断](https://github.com/sh4869221b/niconico-desktop-v/actions/runs/48248622502) · [Microsoft の HLSL 行列仕様](https://learn.microsoft.com/windows/win32/direct3dhlsl/dx-graphics-hlsl-per-component-math#matrix-ordering)

`python -B tools/toolchain/prepare_v053_d3d11.py <v_windows.zip> <new-directory>` で、公式リリース `c53fad065b549fcb50406f59aeea1b1c320541af` の ZIP、元のシェーダー、修正後のシェーダーの SHA-256 を確認する。展開先は作成前の専用ディレクトリを指定する。CI は修正版の各キャッシュ構成で別々の場所に展開する。プロジェクトの既定値を変更せず、`distribution/v/v.exe` を明示して実行する。 [公式 V 0.5.3 ZIP](https://github.com/vlang/v/releases/tag/0.5.3)

Windows Server 2022 x64 の再現コマンドは `.github/workflows/v-windows-ui-v053.yml` にある。同じジョブで GCC の実効 `-O3 -fno-lto`、同じフォント、D3D11 を使う。0.5.3 は公式 UI `1042ba31` と既存互換パッチ、0.5.2 は公式 UI `2f6fd14e` と `legacy_sokol_audio_abi` を使う。修正版は通常のキャッシュ設定および `-nocache` でそれぞれビルドし、V3 のキャッシュログと生成オブジェクト数も記録する。

- 短い描画専用試験では、合成後のウィンドウから位置マーカー、四色テクスチャの向き、平行移動を含むテクスチャ行列での左右反転を照合する。未修正 0.5.3 の陰性対照には画面を読み取れた試行を要求し、修正版は全測定点の一致を要求する。
- アプリの通常ウィンドウを開閉した後、各構成で同一の32秒素材を 25 fps と 30 fps で各2回再生する。試行順を反転する。キャンバス提出、提出期限超過、デスクトップで確認した下限、一時停止と再開を分けて記録する。完走しても画面観測がゼロなら失敗になる。
- 実時間の比較ではソフトウェア時計が PCM キューを消費する。WASAPI の初期化は別に確認する。ホストの実スピーカーからの出力を確認する試験は含まれない。

合成再生での観測方法は [Windows GUI の表示測定](windows-local-presentation.md) を参照。
