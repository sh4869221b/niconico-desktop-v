# Windows 11 x64 長時間音声確認用キット

対象は Niconico Desktop V の配布候補 [16620233877](https://github.com/sh4869221b/niconico-desktop-v/actions/runs/48982880032/artifacts/16620233877) です。ZIP の SHA-256 は `157730abaad85ecc5db3cdfc45c584715a0554798c3f887e3c6df2554063acd5` です。出所は PR 検証コミット `15d1e5fac3b641a8795543ae00d86c1047f84db4`、ソースツリーは main の `66b29a755b35e3714ef107d2763e7f1086b2c816` と同じです。

本キットは未署名の計測器、合成した 180 秒の tone.mp4、BUILD.txt と本書です。計測器は同リポジトリの 94cb6b4 の短時間試験を引き継ぎました。両 ZIP とも GitHub Actions の SHA-256 に照合し、新しい別々のローカル NTFS フォルダーへ展開します。英数字とハイフンの短い絶対パスを推奨します。配布フォルダーは変更しません。

## ローカルでの操作

1. 配布側の `Run-Local.cmd` を起動します。公式ログインは不要です。同じ EXE の他の窓を使わず、計測中は同梱の合成 MP4 だけを開きます。
2. キット側で PowerShell を開き、配布先を合わせて次を実行します。

```powershell
$app = (Resolve-Path 'D:\NicoProduct\NiconicoDesktopV-GUI.exe').Path
$p = @(Get-Process -Name 'NiconicoDesktopV-GUI' -ErrorAction SilentlyContinue |
       Where-Object { $_.Path -ceq $app })
if ($p.Count -ne 1) { throw '対象プレイヤーが1件ではありません' }
$created = [string]$p[0].StartTime.ToFileTimeUtc()
(Resolve-Path .\tone.mp4).Path
```

3. 表示された MP4 のパスを画面から開きます。1.0 倍、アプリ音量 75%、ミュート解除で再生が始まったら 30 秒以内に下記の steady を実行し、120 秒間は操作せず、映像の時刻と音の中断も別に確認します。OS の出力設定は変更しません。

```powershell
.\MeasureAudio.exe capture $app $p[0].Id $created steady
```

4. 操作試験は同じ素材を開き直して行います。各操作後に約 0.4 秒待ち、測定中の約 1.2 秒は操作を止めます。再生・再開・シーク後・ミュート解除後は signal、一時停止中・再生時計が進むミュート中・ミュート状態で再度開いた後・停止中は silence です。各状態に合わせて次のどちらか一つを実行します。

```powershell
.\MeasureAudio.exe capture $app $p[0].Id $created signal
.\MeasureAudio.exe capture $app $p[0].Id $created silence
```

計測器は対象 EXE と素材の SHA-256、PID、作成時刻、パスを照合して対象プロセスツリーの WASAPI 出力を集計します。再生中の素材の確認は画面で行います。システムミックスやマイクの収録、PCM の保存、画面操作、音量変更は行いません。

## 判定

- result と終了値が 0 なら対象測定に合格、1 は照合などの失敗、2 は信号または静音の不一致、3 は音声サービスまたは出力先なし、4 は取得・時間・連続性を確認できない状態です。3 と 4 を合格に含めません。
- 短時間測定の従来基準は 44.1 kHz、左右各 44,100～61,740 フレーム、欠落なし、信号は各全区間の上昇交差 430～450 Hz と絶対値 64 超が半数以上、静音はピーク 2 以下です。
- steady は WASAPI を開いたまま 52,920 フレーム単位で 100 区間すべてを判定します。最終区間には残りを全て含めます。1 区間でも不一致なら合格しません。QPC の単調性・時刻エラーとフレーム数からの経過時間との差 200 ms、全体の取得時間 120,000～120,200 ms も検査します。
- prefix は取得開始からの低振幅フレーム数、interior_max と interior_at は中間の最長低振幅と開始位置、suffix は末尾です。単位は 1/44,100 秒です。先頭を除外せず、最初の区間の first_hz と補助値 first_band を分けて記録します。prefix は再生操作から発音するまでの時間を表しません。途中・末尾に絶対値 2 以下が 8 フレーム以上続く場合や周期が 150 フレーム超の場合も steady を不合格にします。
- 一定音だけでは同位相の欠落・反復をすべて識別できません。WASAPI 計測は物理的な鳴動や聴感を保証しません。

## 配信の対照

検証専用枝の Windows CI で `tests/standard_vod/long_audio_media.py` が合成 MP4 から HLS を再多重化し、映像・音声パケットと 48 kHz ステレオ参照 PCM を照合します。オフラインの素材作成と独立比較にのみ FFmpeg を使います。別ビルドの既存 GUI 試験入口でシーク・ミュート・画質要求の再取得と位置復帰を確認します。画質ごとの配信内容は同じ合成素材です。配布版のローカル欄は MP4 専用です。実配信やアカウントをこのキットでは測定しません。
