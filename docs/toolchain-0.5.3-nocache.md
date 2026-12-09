# V 0.5.3 のアプリビルド比較

互換修正済みの `e37b964ed1402f0e7f9cc7b36fea3ef6f57f7397` を起点に、同じアプリと合成素材で比較する。AVC 単体では `-nocache` による単一 C 翻訳単位が境界検査関数をインライン化し、処理時間を短縮した。アプリでは出力照合、提示間隔、ビルド時間とメモリも測る。 [AVC の独立測定](https://github.com/sh4869221b/niconico-desktop-v/blob/5d3d0a84fce692e4081710e0e31ac7736e4e4feb/docs/media/v053-decoder-profile.md)

| 条件 | V | GCC に渡す追加引数 |
| --- | --- | --- |
| `v052` | 0.5.2 | `-prod -cflags '-fno-lto'` |
| `v053` | 0.5.3 | `-prod -cflags '-fno-lto'` |
| `v053-nocache` | 0.5.3 | `-prod -nocache -cflags '-fno-lto'` |
| `v053-nocache-lto` | 0.5.3 | `-prod -nocache -cflags '-flto'` |

表は V への指定。GCC の実効フラグは各ビルドのログで確認する。0.5.2 の GCC コマンドでは、既定の `-flto` がユーザー指定の `-fno-lto` より後ろに来る。0.5.3 の `v053` と `v053-nocache` が LTO 無効で揃えた比較。独立した LTO 有効条件は最後の行。

アプリの Linux ビルドは同じ GCC、既定 GC と安全検査、公式 UI、音声と提示トレースの条件とする。コンパイラ、公式 UI のリビジョンと互換パッチ、0.5.2 の音声 ABI フラグは [互換検証](toolchain-0.5.3.md) を参照。

## Linux で再現

以下の変数にそれぞれの固定版とフォントのパスを設定する。Xvfb の要件は [ローカル再生](media/local-split-vod.md) を参照。GCC 実行の記録には `strace` を使う。

```sh
taskset -c 0-3 python3 -B tests/toolchain/build_variants.py \
  --v052 "$v052" --v053 "$v053" --ui052 "$ui052" --ui053 "$ui053" \
  --output "$work/builds"

taskset -c 0-3 python3 -B tests/toolchain/compare_probes.py \
  "$work/builds/v052/probe" "$work/builds/v053/probe" "$work/probes.json" \
  --additional "$work/builds/v053-nocache/probe" "$work/builds/v053-nocache-lto/probe"

taskset -c 0-3 python3 -B tests/toolchain/compare_local_gui.py \
  --font "$font" --output "$work/local-gui" \
  "$work/builds/v052/desktop" "$work/builds/v053/desktop" \
  "$work/builds/v053-nocache/desktop" "$work/builds/v053-nocache-lto/desktop"
```

- アプリは条件ごとに空の V キャッシュから初回ビルドし、同じ設定で再ビルドする。`build.json` は実時間、子プロセスを含む CPU 時間と、個々のビルドプロセスの最大 RSS を記録する。ビルドツリー全体が同時に使ったメモリの合計とは異なる。`initial.log` と `rebuild.log` には `-showcc` の出力がある。別のヘッドレス用ビルドで実際の GCC 実行を `gcc.log` に記録する。
- ヘッドレス試験は1組ウォームアップし、4組の順序を変えて計測する。各組で映像ハッシュ・DTS/PTS・PCM が完全一致することを要求する。
- 公式 UI は `--local-split-vod` の入力欄から同じ640×360・30 fps・12.8秒の分離 HLS を開く。4組ずつ順序を反転し、FFmpeg 参照との PTS/RGBA と完全な PCM を照合する。PCM は版同士でビット一致も要求する。入力操作から終了表示までの実時間、アプリプロセスの CPU と RSS、提示欠落、途中のゼロ出力の周期を記録する。RGBA は描画側の提出時に観測し、PCM はペーシング付き仮想 ALSA から採る。ウィンドウへの表示や物理出力とは観測点が異なる。通常のローカル試験では従来どおり追加無音を失敗とする。

Windows の専用検証枝では、固定した V 0.5.3 のヘッドレスプローブとアプリに限って `-nocache -cflags '-fno-lto'` を指定する。同じアプリで NTFS 上の通常・拒否入力、映像と PCM を非対話入口から検証する。既存の UI 起動観測はウィンドウタイトルまでを確認する。
