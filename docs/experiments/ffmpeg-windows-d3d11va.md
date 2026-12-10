# Windows D3D11VA の合成素材診断

Windows x64 上でインストール済みの FFmpeg／ffprobe 7.1.5 を選び、Python 3.11 以降で実行する。合成素材の生成には選択したビルドの libx264 を使う。

```powershell
py -3 -B tests/ffmpeg_backend/windows_d3d11va.py --list-adapters
py -3 -B tests/ffmpeg_backend/windows_d3d11va.py --adapter 0 --ffmpeg 'C:\tools\ffmpeg-7.1.5\bin\ffmpeg.exe'
```

最初のコマンドで目的の GPU の DXGI 序数を確認する。2 番目のコマンドは 640×360 の 24 フレームをローカルで合成し、同じ入力を明示した CPU 復号と D3D11VA で比較する。各プロセスの制限は 20 秒、標準出力と標準エラーはそれぞれ 128 KiB。復号は明示した MOV/fMP4 のローカル入力のみ。処理の途中では音声、表示、ネットワーク、認証を使わない。

## 証拠と失敗

- DXGI の序数、PCI ID と LUID を独立に取得する。FFmpeg の選択した序数と PCI ID を照合する。FFmpeg のログに LUID は含まれないため、同じ PCI ID を持つ複数アダプターは曖昧として拒否する。指定なしや見つからない序数を既定のデバイスに読み替えない。
- 変換フィルターの自動挿入を無効にし、`format=d3d11,hwdownload,format=nv12` を明示する。D3D11 フレームコンテキストを持つ画像が必須で、ソフトウェア画像をアップロードするフィルターは入れない。CPU 復号の画像を同じグラフに通す負の対照が 0 フレームで失敗することを確かめる。
- 全 24 フレームの可視 NV12 画素の SHA-256、DTS、PTS、サンプル長と提示順が CPU 参照と一致した場合にだけ、D3D11VA 復号と CPU への読み戻しを報告する。便宜的なアダプターのログ、途中までの出力、フィルター障害を成功扱いしない。ここで比べる DTS は復号後の rawvideo パケットの DTS で、入力パケットの再順序付けを計測するものではない。

実装の根拠は、FFmpeg 7.1.5 の [D3D11VA のアダプター選択](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavutil/hwcontext_d3d11va.c#L584-L622)、[hwdownload の各フレーム検査と転送](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavfilter/vf_hwdownload.c#L103-L140)、Microsoft の [DXGI アダプター列挙](https://learn.microsoft.com/en-us/windows/win32/api/dxgi/nf-dxgi-idxgifactory-enumadapters)。

## GUI への接続境界

現行 GUI は子プロセスから BGRA を受けて RGBA に変換し、既存のストリーミングテクスチャに渡す。D3D11 面を明示的に CPU へ読み戻し、既存の出力サイズに変換すれば、その後の契約は共用できる。ただしこの診断は接続していない。640×360 の NV12 はフレームあたり 345,600 B、既存 BGRA パイプのペイロードは 921,600 B で 30 fps なら約 27.65 MB/s。GPU からの読み戻し、色変換、テクスチャへのアップロードの帯域と時間は別に計測が必要。

通常プレイヤーに接続する場合は、選択アダプターとフレーム経路を起動ごとに確認し、子プロセス終了時に既存の実デバイス時計とキューの契約を維持する。CPU コピーを避ける場合は、同じアダプター上での共有可能な D3D11 テクスチャ、同期、サーフェスの所有権、弾幕合成の動作を検証する必要がある。現行の rawvideo パイプから GPU 面をそのまま取得することはできない。

## 検証範囲

Linux の FFmpeg 7.1.5 で同じ生成処理と CPU 参照が 24 フレームを出力し、CPU 入力に対するハードウェア専用グラフは 0 フレームで失敗した。証拠の受理条件は単体試験でも確認する。Windows CI の DXGI 列挙は Windows ABI の確認であり、ハードウェア復号の確認は上記コマンドの成功が必要。
