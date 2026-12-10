# Windows x64 の FFmpeg D3D11VA 選択

設定画面でインストール済み ffmpeg.exe を指定します。Media Foundation が既定で、FFmpeg CPU と FFmpeg D3D11VA を個別に選べます。D3D11VA は表示されたアダプターを明示選択してから保存し、次の動画から使用します。アダプターの表記は DXGI 序数と PCI ID です。ソフトウェア・リモート・PCI ID が重複する項目は選択肢から除外します。

再生ごとに同じ序数と PCI ID が一意に対応するかを確認します。復号を開始した後も FFmpeg の診断で選択先を照合し、実際に D3D11 フレームを取得できた場合だけ読み戻します。端点や FFmpeg/ffprobe の不適合、アダプター消失、ハードウェアフレームの失敗はプレイヤーに理由を出します。CPU へのフォールバックはありません。現時点の描画は NV12 を CPU に読み戻し、640×360へ変換します。対応するハードウェア面を取得できない形式はエラーになります。

## 反復 A/B

- 同じ Boehm GUI バイナリ、同一の FFmpeg/ffprobe、同一 SHA-256 の720p30／1080p30・各22秒の合成素材、同じウィンドウ寸法・音声機器・画面構成で試行します。設定差は CPU と選択済み D3D11VA だけです。CPU/GPU の順と逆順を交互にして、各解像度で少なくとも3組。最初にウォームアップを1組取り、集計と分けます。
- [Boehm GUI のビルド条件](ffmpeg-windows-gui.md)を使います。`windows_ffmpeg_hd_auto.py` はカタログと通常 GUI プレイヤーを起動し、隔離された通常の再生設定に CPU または D3D11VA を保存します。CPU 試行は `--adapter` を省略、GPU は `--adapter <DXGI序数>` を指定します。FFmpeg 名、フォント、ランタイムは前回と同じものを使います。既存の合成素材を `--fixture <dir>` に渡し、各回の表示ハッシュを突き合わせます。
- 端末を2つ開き、計測側で先に次のコマンドを実行します。再生側は同じ `C:\sandbox\trial-01` を新規試行のパスに指定します。サンプラーは試行のカタログ、子プレイヤー、FFmpeg/ffprobe だけを照合して出力します。認証や画面、PCM は採取しません。

```powershell
powershell -NoProfile -File tests/standard_vod/windows_ffmpeg_trial_counters.ps1 -Trial C:\sandbox\trial-01 |
  Tee-Object C:\sandbox\trial-01-counters.jsonl
```

- 同じ media PTS 区間（例 4〜18秒）で、プロセス別の累積 CPU 秒の差を比較します。終了直前を含む総 CPU 秒とは分けます。Video Decode は FFmpeg の同じ LUID・物理ノード・エンジン番号の行を対応付け、平均、p95、観測回数を記録します。カウンター名がローカライズされている場合は `-GpuCounter` で該当パスを渡します。未対応・サンプルなしを0%と見なしません。 [Get-Counter の仕様](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.diagnostics/get-counter)
- 各再生の `texture_uploads` と入力660枚の差、最終 PTS、初回更新から観測 EOS までの時間、WaveOut 時計、子プロセス回収を比較します。テクスチャ更新数は物理ディスプレイによる表示回数と区別します。別試行の画素オラクルを性能測定に含めません。Windows CI の失敗系は、保存済みアダプターを一意に確認できない場合に CPU へ移行せず終了することを確認します。
