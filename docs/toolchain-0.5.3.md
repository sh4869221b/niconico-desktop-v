# V 0.5.3 移行検証

このページは 0.5.2 との比較記録です。通常開発は [V 0.5.3 の開発環境](development.md) を使います。

アプリの比較は `3bacec815b4213aa8e346217cc1b3c817f95cd03` から始めた。最初は公式 UI、アプリソース、合成素材、GCC とフラグを固定して V だけを交換した。移行候補の Windows CI は両コンパイラで、同じアプリソースとローカル素材を試す。

## 固定版

| | V 0.5.2 | V 0.5.3 |
| --- | --- | --- |
| V コンパイラ | `7647ce1c6fad63b5578bc07883139906de74b2f8` | `c53fad065b549fcb50406f59aeea1b1c320541af` |
| 公式 Linux x64 ZIP SHA-256 | `86caf9e70c3342d48ef19eb4f6c47b709f18c90ae86255520d5c29df6b482e23` | `e4af4b5a14bba7c070e1a0fdf504b28e96ed9a040a7c6ffdbe7d4c9fed7501e7` |
| 公式 Windows x64 ZIP SHA-256 | `5f1d619b6b04a2b54b4ad21826a25bdcba2acf75a941c8f72fc95672b6b064ca` | `a77196c097ca6a720c4d03bb46fc398429afc2dc05a25bf597972f9ff41d7274` |
| 公式 `vlang/ui` | `2f6fd14e67cf3da8cae1dff162493b762ffc8289` | `1042ba31b0d4b07eca0b221f58bcc5940a2307f8` と付属パッチ |

各 ZIP は公式配布から取得し、SHA-256 と `v version` を照合する。 [V 0.5.2 の配布一覧](https://github.com/vlang/v/releases/expanded_assets/0.5.2) · [V 0.5.3 の配布一覧](https://github.com/vlang/v/releases/expanded_assets/0.5.3)

## 互換修正

- 0.5.3 は V3 が既定で、旧コンパイラへのフォールバックが廃止された。元の公式 UI で、旧整数型、描画パイプライン型、可変レシーバーにコンパイルエラーが出た。最初の公式 V3 移行コミットに固定し、互換パッチで旧整数型が残る2箇所を更新した。 [V 0.5.3 の変更ログ](https://github.com/vlang/v/blob/c53fad065b549fcb50406f59aeea1b1c320541af/CHANGELOG.md) · [公式 UI の移行コミット](https://github.com/vlang/ui/commit/1042ba31b0d4b07eca0b221f58bcc5940a2307f8)
- そのままの公式 V3 移行コミットでは、Linux の UI 初期化が `UI.add_font` でクラッシュした。V3 の生成コードは型を絞った描画デバイスを複製してから Sokol を開始し、元のコンテキストのフォントポインターが初期化されなかった。パッチはコンストラクターで設定済みの `gui.gg` を使い、同じ描画コンテキストで起動する。 [公式 UI 互換パッチ](../tools/toolchain/ui-v053-compat.patch)
- V3 の C 生成は、固定長配列を持つ AVC の入れ子の既定値を C の不正な配列初期値にした。既定値を同じ2個の `-1` を返す値コンストラクターにした。ローカル Linux 読み込みの ABI 型、プレイヤー子プロセスの標準 JSON API、Sokol のコールバック引数型を更新した。0.5.2 の音声ビルドは `-d legacy_sokol_audio_abi` で既存のコールバック型を選ぶ。
- Windows ではファイル情報とウィジェット破棄の Win32 宣言を V 標準ライブラリと一致させた。ウィジェットの実際の Win32 宣言は SDK ヘッダーから取得する。Sokol の `sg_range.size` は `size_t`、`SendMessageW` の `WPARAM` は符号なしポインター幅、`LPARAM` と `LRESULT` は符号ありポインター幅。V3 の `uint` と `C.ptrdiff_t` が生成 C の `size_t` と `ptrdiff_t` になることを確認した。ABI 試験は SDK 型の幅・符号、32 ビットを越える値の往復を確認する。 [ABI 試験](../tests/toolchain/windows_abi_test.v)
- 最初の Windows CI は V3 が複数行リテラルに残す CRLF により、HLS の拒否試験が入力へ検査対象のタグを挿入できず失敗した。改行に依存しない挿入へ変更し、挿入が成立したことも検査する。UI パッチとその適用先は LF で取得する。

## Linux で再現

各コンパイラの前で以下を設定し、展開先と `verify_root` は版ごとに分ける。Linux の依存パッケージ、フォントと合成素材の条件は [ローカル再生](media/local-split-vod.md) を参照。

```sh
export VMODULES="$verify_root/modules"
export XDG_CACHE_HOME="$verify_root/cache"
export VCACHE="$verify_root/cache/v"
export V3CACHE="$verify_root/cache/v3"
mkdir -p "$VMODULES" "$VCACHE" "$V3CACHE"
git clone https://github.com/vlang/ui "$VMODULES/ui"
git -C "$VMODULES/ui" -c core.autocrlf=false checkout --detach "$ui_sha"
# 0.5.3 の UI に適用
git -C "$VMODULES/ui" apply "$PWD/tools/toolchain/ui-v053-compat.patch"

v -prod -cc gcc -cflags '-fno-lto' -path "$PWD/modules|@vlib|@vmodules" \
  -o "$verify_root/probe" tests/standard_vod/probe
python3 -B tests/standard_vod/verify.py --stream "$verify_root/probe"
python3 -B tests/standard_vod/verify_seek.py "$verify_root/probe"
python3 -B tests/standard_vod/verify_formats.py "$verify_root/probe"

# 0.5.2 の対照だけ -d legacy_sokol_audio_abi を追加
v -prod -cc gcc -cflags '-fno-lto' -d demo_audio -d stream_trace \
  -d builtin_writeln_should_write_at_once -path "$PWD/modules|@vlib|@vmodules" \
  -o "$verify_root/NiconicoDesktopV" cmd/niconico-desktop-v
python3 -B tests/standard_vod/local_gui.py --require-complete-images \
  --player "$verify_root/NiconicoDesktopV" --font "$font" --output "$verify_root/local"
python3 -B tests/guest_readiness/gui_smoke.py \
  "$verify_root/NiconicoDesktopV" "$font" --output "$verify_root/guest"
```

Linux の実行比較は `python3 -B tests/toolchain/compare_probes.py /path/to/052/probe /path/to/053/probe /path/to/comparison.json` で行う。同一の生成素材を各版につき1回ウォームアップし、順番を交互にして3回ずつ計測する。映像のハッシュ、DTS/PTS、PCM の完全一致を要求し、実時間、ユーザー＋システム CPU 時間、最大 RSS を記録する。CPU を固定する場合は両版同時に `taskset` で制約する。これはヘッドレスの短い合成素材の処理時間。GUI の提示間隔や実機の速度は別の測定になる。

Windows CI はネイティブ x64 アプリをビルドし、合成2本の画像と PCM、および NTFS の入力拒否を非対話入口で照合する。ウィンドウ観測はデスクトップがあれば行い、実行有無と観測結果はジョブのログで判定する。

## Linux の観測結果

| 項目 | 0.5.2 | 0.5.3 |
| --- | --- | --- |
| 同じ CLI フラグでの実時間の中央値 | 1.226 秒 | 2.059 秒 |
| 同じ CLI フラグでの CPU 時間の中央値 | 1.222 秒 | 2.055 秒 |
| 上記試行での最大 RSS | 22,200 KiB | 23,344 KiB |
| 実際に GCC の O3・LTO 無効を揃えた CPU 時間の中央値 | 1.233 秒 | 2.008 秒 |

両方の3対で映像ハッシュ、DTS/PTS、PCM は完全一致した。0.5.2 では V の同じ CLI フラグでも後置の `-flto` が有効になるため、独立した比較では 0.5.2 の引数を `-no-prod-options -cflags '-O3 -fno-lto'` とした。0.5.3 のメディア向け GCC 実行は `-O3 -fno-lto`。両版とも Boehm GC を使用した。同じ条件でも、短い合成素材の CPU 時間は約63%増えた。低頻度サンプリングでは V3 の配列読み書きや AVC 補間周辺に処理が見えた。個別の寄与率と、単一の生成 C にする診断ビルドの改善幅は未確定。

仮想画面では両版で通常起動と合成検索、別窓への日本語題名の送信と切り替えを確認した。初回の 0.5.3 ローカル再生で 25 fps の64枚・30 fps の48枚、122,880・76,800 PCM フレームが揃い、FFmpeg との差は最大1 LSB、追加無音は0だった。厳格な再試験では 0.5.3 の 25 fps で8枚の提示抜けがあり、0.5.2 にも別の試行で追加無音があった。ヘッドレスの完全一致を実時間の保証には使わない。現段階では既定ツールチェーンの更新を保留する。
