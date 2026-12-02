# ネイティブプレイヤーの CI スモーク

`feat/v-b-presentation` の push で、GitHub ホストの Ubuntu 24.04 と Windows Server 2022 を使って検証します。各ホストで checkout が実行対象の SHA と一致することを確認します。ワークフローのリポジトリ権限はコンテンツの読み取りです。Windows 実行ファイルはランナーの一時ディレクトリで確認します。

## ツールチェーン

- V 0.5.2 のリビジョンは `7647ce1c6fad63b5578bc07883139906de74b2f8` です。公式 Linux x64・Windows x64 配布 ZIP を SHA-256 で検証してから展開します。[V 0.5.2](https://github.com/vlang/v/releases/tag/0.5.2)
- 公式 UI は `2f6fd14e67cf3da8cae1dff162493b762ffc8289` を取得し、チェックアウト結果を確認します。[vlang/ui の固定リビジョン](https://github.com/vlang/ui/commit/2f6fd14e67cf3da8cae1dff162493b762ffc8289)
- Windows はホストの x64 MinGW GCC を使用します。Linux は GCC と X11・EGL・OpenGL の開発ヘッダーを使います。[Windows Server 2022 ランナー](https://github.com/actions/runner-images/blob/main/images/windows/Windows2022-Readme.md)

## 試験範囲

両ホストで PCM 比較器の合成テストを実行し、途中への無音挿入、入力の順序違い、破損、欠落を判別します。実際の仮想 ALSA 計測は Linux 上で別途再現できます。 [仮想 ALSA の計測](media/audio-gap.md)

両ホストで `modules/app`、`modules/niconico`、`modules/media`、`modules/danmaku`、`modules/librarymodel` と、アプリのプレイヤーおよびライブラリ統合の試験を実行します。合成 fMP4 HLS の復号、フレーム選択、シーク、ステレオ PCM、コメント追従とユーザー NG、ライブラリの保存・復元も対象です。Windows では共有違反時に保存済みデータを保持する試験も実行します。試験は固定の合成データで実行します。

両ホストで、既定 GC のまま `-d demo_audio` を付けた0.4秒素材、2秒素材、短期参照2枚の素材、短期参照4枚の3.2秒素材、非参照Bを含む4画像の素材でプレイヤーテストを実行します。合成素材の時刻と RGBA・PCM の参照値に加え、音声デバイスを開かずコールバックの書き込み範囲と EOF を確認します。Windows 上で通常版、2秒検証版、短期参照2枚版、短期参照4枚版、非参照B版をリンクし、x64 PE ヘッダーを検査します。実機での起動、画面描画、入力操作、WASAPI の可聴出力は別途確認が必要です。 [360p の素材と再現手順](media/player-360p.md)

下記は、固定バージョンの V を PATH に置き、`VMODULES/ui` に固定リビジョンの UI を取得した Linux 上での再現手順です。

```sh
v -cc gcc test modules/app modules/niconico modules/media modules/danmaku
for test in modules/librarymodel/{model,store}_test.v cmd/niconico-desktop-v/{library_view,player}_test.v; do
  v -cc gcc -path "$PWD/modules|@vlib|@vmodules" "$test" || exit
done
v -cc gcc -d demo_audio -d demo_360p -path "$PWD/modules|@vlib|@vmodules" cmd/niconico-desktop-v/player_test.v
v -cc gcc -d demo_audio -d demo_native_preview -path "$PWD/modules|@vlib|@vmodules" cmd/niconico-desktop-v/player_test.v
v -cc gcc -d demo_audio -d demo_multiref -path "$PWD/modules|@vlib|@vmodules" cmd/niconico-desktop-v/player_test.v
v -cc gcc -d demo_audio -d demo_fourref -path "$PWD/modules|@vlib|@vmodules" cmd/niconico-desktop-v/player_test.v
v -cc gcc -d demo_audio -d demo_b_preview -path "$PWD/modules|@vlib|@vmodules" cmd/niconico-desktop-v/player_test.v
```
