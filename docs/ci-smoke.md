# 開発ブランチの CI

`dev/v0.5.3` への push と、この枝を対象にした pull request で実行します。各ホストで checkout と対象の SHA を照合します。V 0.5.3 と公式 UI の取得には、開発者と同じ [隔離セットアップ](development.md) を使います。

- [通常ビルドのスモーク](../.github/workflows/v-ci-smoke.yml) は Ubuntu 24.04 と Windows Server 2022 で全モジュール、アプリ、PCM検証器、合成プレイヤーを試験します。アプリは通常の描画方式でビルドし、Windows では x64 PE を確認します。
- [Windows D3D11 とローカル再生](../.github/workflows/v-split-vod-windows.yml) は HLSL 修正済みの配布物で ABI と NTFS 境界を確認します。固定の FFmpeg を独立参照として非対話の映像・PCMを照合します。D3D11 の画面試験は、合成パターンの色と通常ウィンドウを検査し、合成25 fps・30 fpsを1回ずつ再生して画面上の映像マーカーを確認します。

画面の抜き取り観測で確認できた枚数と、アプリの描画期限を過ぎた枚数は別の指標です。実音はこの試験の対象外です。 [Windows D3D11 の検証記録](media/windows-v053-d3d11-fix.md)
