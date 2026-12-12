# Windows x64 のローカル HLS 表示検証

元の Windows Server 2022 検証では、固定した V・公式 V UI の Direct3D 11 オプションを使って `--local-split-vod` の通常ウィンドウを起動する。検証スクリプトは自分で起動したプロセスのウィンドウを特定し、その入力欄に合成素材のマスターを入力する。8 秒付近で一時停止ボタンを押し、約 0.9 秒後に同じボタンで再開する。素材は既存の 360p 合成 GOP と新たに生成した連続 AAC を使う 25 fps と 30 fps の各 32 秒で、NTFS 境界、8 KiB／64 KiB／256 KiB、40 断片、12 枚と PCM の既存上限に従う。

- **キャンバス**では、画像を描画する指示が入った UI フレームを、次の描画コールバックに達して前の Sokol コミットが完了した時点で記録する。PTS と再生時計も残す。同じ画像の再描画は加算しない。完走した場合はソースの期待数との差をキャンバスに提出されなかった画像数とする。遅延は提出時の音声キュー時計と画像 PTS の差。
- **デスクトップ**では、検証時だけキャンバス外に描く画像番号を、前面ウィンドウの合成済み画面からサンプリングする。確認できた異なる番号の数は、実画面への提示を確認した下限。サンプルで見えなかった番号には、サンプリング間隔中の提示が含まれ得る。キャンバスへの描画指示から最初の観測までの時間にはサンプリング待ちが含まれる。物理画面の測定は行わない。
- **音声**では、別の非対話試験で独立 FFmpeg 参照と PCM を照合する。GUI 試験はまず既存の WASAPI 初期化を試み、初期化の成否とコールバック時計の進行を区別する。利用できない場合は別プロセスで検証専用のソフトウェア時計を選択する。この時計は同じ PCM キューを実時間で消費する。音声デバイスへは出力しない。Windows CI はスピーカーからの音を検証しない。

Windows の既定 OpenGL 経路では CI 上で終了コード 139 が観測されたため、検証ビルドは明示的に `-d sokol_d3d11` を使う。通常ビルドの既定値は維持する。元の計測を再現するには Windows x64 のデスクトップで、固定済みの V、公式 V UI、Noto Sans CJK JP の OTF、素材生成用 FFmpeg を用意して行う。診断フラグなしのアプリでは、観測マーカー、トレース、ソフトウェア時計は無効。

```powershell
v -prod -arch amd64 -cc gcc -cflags '-fno-lto' -d demo_audio -d local_vod_ci -d local_vod_ui_probe -d sokol_d3d11 -path "$PWD/modules|@vlib|@vmodules" -o NiconicoDesktopV.exe cmd/niconico-desktop-v
python -B tests/standard_vod/windows_presentation.py ./NiconicoDesktopV.exe /path/to/NotoSansCJKjp-Regular.otf ./presentation-evidence
```

入力イベントには、対象ウィンドウを指定する Win32 ウィンドウメッセージを使用する。ウィンドウの探索、入力が届かない場合、100% 以外の DPI、画面サンプリングが利用できない場合は、取得できた証拠の範囲を分けて出力する。 [PostMessageW](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-postmessagew) · [BitBlt](https://learn.microsoft.com/en-us/windows/win32/api/wingdi/nf-wingdi-bitblt)

V 0.5.2 と 0.5.3 の移行候補における再現手順は [同一ジョブでの比較](windows-ui-v053-compat-comparison.md) を参照。
