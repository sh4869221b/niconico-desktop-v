# vlang/gui の FFmpeg ソフトウェア再生試験

この枝は `--gui-stream` の配信プレイヤーにインストール済み FFmpeg の選択を追加する。設定画面でローカルの `ffmpeg.exe` の絶対パスを入力し「FFmpeg 試験版を使う」を選ぶ。同じディレクトリの `ffprobe.exe` が必要。バージョンとビルド設定を照合する。欠落・非互換・音声デバイスを開けない場合は再生画面に理由を表示する。

既定は Media Foundation。「Media Foundation を使う」で再選択できる。変更は次の動画に適用される。再生中の同じ動画は、画質変更や視聴許可更新でも選んだ方式を維持する。公式 WebView2 の認証と視聴許可取得は既存経路を通る。子プロセスには選択した方式と、親アプリが発行したループバック中継だけを渡す。FFmpeg モードの自動画質は軽量トラックを要求する。

## 提示と制限

- FFmpeg はソフトウェア復号を明示して起動し、未暗号化の分離 fMP4 HLS を連続復号する。プロセス内で BGRA と48 kHzステレオ PCM を扱う。GPU 復号を選ぶモード、FFmpeg 自動導入・同梱、静かな方式切替は設けていない。
- Windows WaveOut のプレイ位置を音声クロックに使う。デバイスが受け取る曲の先行無音は、映像と音声の PTS の差に対応する。キューは映像32枚、パイプイベント8件、デバイス12バッファに制限する。RGBA 変換後の描画は既存のプレイヤーを使う。
- シークと画質切替では古い子プロセスとバッファを終了・破棄し、指定位置と一時停止状態で開き直す。FFmpeg 7.1.5 の入力側シークでは、合成 fMP4 の断片途中への着地を観測した。試験版は先頭から復号し指定位置で切り出すため、シークと画質変更時の再開位置は先頭180秒まで。パイプの無出力タイムアウトに達した場合も明示エラーになる。4時間を超える VOD は拒否する。
- 中継の資源制限を据え置く。PCM はパイプと音声バッファにのみ保持し、ファイルに書き出さない。FFmpeg 子プロセスは開始前に Windows のジョブオブジェクトへ登録し、プレイヤーが強制終了された場合もジョブを終了する。FFmpeg 版で未対応の形式はエラーになる。

[従来の短尺復号プローブと再現手順](installed-ffmpeg-v.md)

## 試験状況

Linux では22秒の合成 HLS を同じ Matroska パイプ形式で読み、全550枚の順序とPCMの総サンプル範囲を照合した。Windows の GUI 試験は実デバイスでの進行を要求する。初回のホストでは、保存した方式が再起動後の実プレイヤーへ渡り、FFmpeg の選択が表示された後に音声デバイスの初期化で停止した。エラーを出した状態で MF へ自動切替する動作はない。

## イベント読み取りの Windows 回帰

Windows の FFmpeg 連続再生は、子の標準出力が読めるときに通知を受ける、オーバーラップ I/O のバイトパイプを使う。短い待機期限で取消を確認し、世代の終了時は子の終了と読み取りの完了を確認してからバッファーを解放する。FFmpeg の検出・ffprobe・WaveOut・映像と音声のキュー・既定の Media Foundation は従来の契約を維持する。Windows CI では、部分読み、EOF までのデータ回収、待機中の取消と子プロセス回収、次の世代への独立したデータ受信をネイティブなテスト子プロセスで確認する。

360p25 の22秒合成素材で、実機上の `-gc none` コンソール対照は従来方式が30.011秒で233枚、イベント方式が22.613秒で550枚を提示して EOS に到達した。イベント方式で12.1秒に一時停止シークし、先頭12.120秒のプレビューで700 msの時計ドリフトが0。再開から9.931秒で EOS、最終映像21.960秒、音声476,992サンプルの提出と消費が一致した。終了と再生中の取消では子プロセスは0。GUI の Boehm ビルド、HD の素材、スピーカーの可聴性は下記の別測定として扱う。

## Boehm GUI の 720p30 / 1080p30 手動測定

Windows x64 で、既存の vlang/gui テキストランタイムと日本語フォント、インストール済み同一ビルドの FFmpeg/ffprobe、動作する既定の音声デバイスを使う。まず検証対象 SHA をチェックアウトし、FFmpeg 検証 CI に揃えて通常の Boehm GC とネイティブの GUI をビルドする。テストタグは合成中継と画面側の数値トレースを有効にする。認証やネットワーク配信は使わない。

```powershell
py -3 -B tools/toolchain/development.py setup --gui-player
py -3 -B tools/toolchain/development.py build --gui-player --d3d11 --output C:\sandbox\NiconicoDesktopV.exe -- -no-prod-options -arch amd64 -cflags '-O3 -g -fno-omit-frame-pointer -fno-lto -fno-strict-aliasing -fwrapv' -gc boehm -d mf_ui_probe -d watch_ui_probe
py -3 -B tests/standard_vod/windows_ffmpeg_hd_manual.py 720p C:\sandbox\NiconicoDesktopV.exe C:\tools\NotoSansCJKjp-Regular.otf C:\tools\ffmpeg-7.1.5\bin\ffmpeg.exe C:\sandbox\ffmpeg-hd-720
py -3 -B tests/standard_vod/windows_ffmpeg_hd_manual.py 1080p C:\sandbox\NiconicoDesktopV.exe C:\tools\NotoSansCJKjp-Regular.otf C:\tools\ffmpeg-7.1.5\bin\ffmpeg.exe C:\sandbox\ffmpeg-hd-1080
```

各試行で、起動した合成カタログの「設定」で示された FFmpeg を明示選択する。`synthetic` を検索して最初の動画を開き、画像の動きと音を観察する。連続測定では一時停止、シーク、画質切替をしない。「再生完了」の後にプレイヤー、カタログの順に閉じる。各試行は新規テストディレクトリを使い、通常プロファイルは開かない。

- 表示される素材ハッシュと入力数は、22秒の合成 H.264/AAC に対して求める。ffprobe が動画の寸法と660枚、音声形式を照合する。入力の720p／1080pは既存 FFmpeg 経路により640×360の描画用フレームへ変換される。
- `texture_uploads` は GUI が画像を更新した回数。提示時刻の順序、30 fps の格子との一致、WaveOut 時計の最終位置、EOS、最初のアップロードから観測 EOS までの時間を出す。スワップチェーンの表示やピクセル同等性は別の検査。
- 音声信号の追加対照には、既存の `tests/standard_vod/windows_process_audio.cpp` を開発者用 PowerShell で `cl /EHsc /O2 tests\standard_vod\windows_process_audio.cpp ole32.lib mmdevapi.lib` でビルドできる。合成プレイヤーのプロセス ID を試行フォルダーの `catalog.trace` の `gui-child` で確認し、その子プロセスの再生中だけ `windows_process_audio.exe <pid>` を実行する。約1.2秒の WASAPI プロセスループバックから非無音フレーム数とピーク値だけを出力する。測定対象のウィンドウの音がスピーカーから聞こえるかは現地の観察で記録する。
