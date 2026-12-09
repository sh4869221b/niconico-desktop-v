# Windows GUI の V 0.5.2 と V 0.5.3 比較

移行候補 `e37b964ed1402f0e7f9cc7b36fea3ef6f57f7397` に、`c5c537e05383c40fbe1c77cba8d8c803a5dbd3b8` の計測器を移す。一時停止ボタンと計測器の時計は診断ビルド用。D3D11 は計測時だけ選び、アプリの既定描画、音声、NTFS の境界、デコーダーは移行候補のまま。 [移行候補の Windows x64 CI](https://github.com/sh4869221b/niconico-desktop-v/actions/runs/48244773333)

公式 UI の V3 移行版 `1042ba31` と既存互換パッチを組み合わせると、V 0.5.2 の Windows 向け型検査で `uint` と描画コンテキストの `r` がエラーになる。同じ UI を適用するには追加の移植が必要なため、移行候補で検証済みの構成を使う。0.5.2 は公式 UI `2f6fd14e` と `legacy_sokol_audio_abi`、0.5.3 は公式 UI `1042ba31` と付属互換パッチ。この計測の差には UI と V の描画ライブラリも含まれる。 [ツールチェーン移行の記録](../toolchain-0.5.3.md)

同じ Windows Server 2022 x64 ジョブで同じ GCC、Noto Sans CJK JP、D3D11、Boehm GC を使う。別々のモジュールとキャッシュを使い、GCC には両版で `-O3 -fno-lto -fno-strict-aliasing -fwrapv` を指定する。`-no-prod-options` で V 側が追加する GCC の最適化指定を抑え、`-showcc` で記録する。再現手順は `.github/workflows/v-windows-ui-v053.yml` にある。

25 fps と 30 fps の32秒素材を各1回生成し、版を交互に各3回、同じ診断用ソフトウェア時計で測る。両レートで先行する版を入れ替える。キャンバスに提出した枚数、期限を過ぎて提出されなかった枚数、デスクトップを抜き取り観測して確認した下限を別々に数える。停止と再開は PCM キュー時計で照合する。短い WASAPI 確認は実時間比較後に実施する。PCM の生成と時計の消費はスピーカー出力と区別する。 [表示計測の定義](windows-local-presentation.md)
