# 配布版のローカル音声検証

対象は Windows 11 x64 の配布成果物 16620233877 です。配布 ZIP とこの計測 ZIP をそれぞれ GitHub Actions 記載の SHA-256 と照合し、別々のローカルフォルダーへ展開します。通常の絶対パスを使い、配布フォルダーの中身は変更しません。

配布側の Run-Local.cmd を起動し、画面から計測 ZIP の tone.mp4 だけを開きます。1.0 倍、音量 75% を基準にします。下記の app は起動した配布側の実行ファイルを指定します。候補が 1 件のときだけ進みます。

```powershell
$app = (Resolve-Path 'D:\NicoProduct\NiconicoDesktopV-GUI.exe').Path
$p = @(Get-Process -Name 'NiconicoDesktopV-GUI' -ErrorAction SilentlyContinue |
       Where-Object { $_.Path -ceq $app })
if ($p.Count -ne 1) { throw '対象のローカルプレイヤーが1件ではありません' }
$created = [string]$p[0].StartTime.ToFileTimeUtc()
.\MeasureAudio.exe capture $app $p[0].Id $created signal
.\MeasureAudio.exe capture $app $p[0].Id $created silence
```

再生中に signal、一時停止中に silence、再開後に signal、時計が進むミュート中に silence、解除後に signal を個別に測ります。停止ボタンで停止中も silence を測れます。操作後に約 0.4 秒待ち、約 1.2 秒間は同じ状態を保ちます。終端に近い場合は画面で先頭へ戻します。起動・操作・終了は画面の正規操作で行います。

計測器は PID と作成時刻、実行ファイルのパスと固定 SHA-256、同梱合成素材の SHA-256 を照合します。対象プロセスツリーのみの WASAPI ループバックを集計します。ファイルを開いたことは画面で確認してください。計測器は PCM を保存しません。

| result / 終了値 | 意味 |
| --- | --- |
| 0 | 完全な取得で期待どおり |
| 1 | 引数・ファイル・プロセス照合等の失敗 |
| 2 | 完全な取得で厳格な信号または静音条件に不一致 |
| 3 | 音声サービスまたは有効な出力先が利用不可 |
| 4 | WASAPI エラー・取得不足・欠落 |

完了条件は 44.1 kHz ステレオ、44,100～61,740 フレーム、欠落なし。信号は左右とも全取得での交差数から求めた 430～450 Hz と、絶対値 64 超が半数以上。静音はピーク 2 以下です。スペクトルの最大成分、通常周期、quiet_prefix は補助値です。過去には合成音と独立対照の両方で取得先頭に 1,387 フレームの低振幅を観測し、全区間推定で 427～428 Hz となりました。同様でも厳格判定は維持します。計測できるのはソフトウェアループバックまでです。
