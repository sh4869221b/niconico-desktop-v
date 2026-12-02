# ネイティブプレイヤーの CI スモーク

```feat/v-ci-smoke``` の push で、GitHub ホストの Ubuntu 24.04 と Windows Server 2022 を使って検証します。ワークフローのリポジトリ権限はコンテンツの読み取りです。Windows 実行ファイルはランナーの一時ディレクトリで確認します。

## ツールチェーン

- V 0.5.2 のリビジョンは `7647ce1c6fad63b5578bc07883139906de74b2f8` です。公式 Linux x64・Windows x64 配布 ZIP を SHA-256 で検証してから展開します。[V 0.5.2](https://github.com/vlang/v/releases/tag/0.5.2)
- 公式 UI は `2f6fd14e67cf3da8cae1dff162493b762ffc8289` を取得し、チェックアウト結果を確認します。[vlang/ui の固定リビジョン](https://github.com/vlang/ui/commit/2f6fd14e67cf3da8cae1dff162493b762ffc8289)
- Windows はホストの x64 MinGW GCC を使用します。Linux は GCC と X11・EGL・OpenGL の開発ヘッダーを使います。[Windows Server 2022 ランナー](https://github.com/actions/runner-images/blob/main/images/windows/Windows2022-Readme.md)

## 試験範囲

両ホストで `modules/app`、`modules/niconico`、`modules/media` の単体試験と `player_test.v` を実行します。再生試験は合成 fMP4 HLS のデコード、フレーム選択、再生時計、シーク、ステレオ PCM を検査します。オフラインの既定テストを使うため、公開 API への通信、Cookie、FFmpeg による比較、フォントの取得、GUI 操作は不要です。

Windows は同じホストでユニットテストを実行し、音声対応のプレイヤーもリンクして x64 PE ヘッダーを検査します。実機での起動、画面描画、入力操作、WASAPI の可聴出力は別途確認が必要です。

下記は、固定バージョンの V を PATH に置き、`VMODULES/ui` に固定リビジョンの UI を取得した Linux 上での再現手順です。

```sh
v -cc gcc test modules/app modules/niconico modules/media
v -cc gcc -path "$PWD/modules|@vlib|@vmodules" cmd/niconico-desktop-v/player_test.v
```
