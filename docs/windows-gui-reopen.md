# Windows の合成 HLS 再オープン試験

[PR #2 の初回実行](https://github.com/sh4869221b/niconico-desktop-v/actions/runs/48961201937/job/150590576809)では、1回目の再生、画質の往復、3.996495 秒への復元、音量検査を通過した。最後の音量出力は 10:12:36.201 UTC、タイムアウト後のログ出力開始は 10:12:48.392 UTC。ログは失敗時にまとめて出すため、この時刻からマウスイベントの時刻は求められない。

一覧側の記録には `catalog-play thumbnail` と `gui-child` が各1回、世代3で `gui-child-closed 3 0` が1回あった。2回目のクリック直前まで、元の一覧・履歴と前の窓の消滅を確認できた。[当時の試験](https://github.com/sh4869221b/niconico-desktop-v/blob/1221d2c597c736d10e6b4ad1817d9c9eb3b3f74f/tests/standard_vod/windows_watch_stream_gui.py#L373-L392)は、一覧を前面にする要求を出してすぐに左クリックを送信し、2個目の子プロセスを12秒待って失敗した。

[一覧での再生要求](../cmd/niconico-desktop-v/gui_catalog_d_gui_player.v#L742)を記録してから[子の起動と配信要求](../cmd/niconico-desktop-v/gui_catalog_watch_d_gui_player.v#L8)に進む。今回は2回目の再生要求の記録まで届いていない。[同じ SHA の再実行](https://github.com/sh4869221b/niconico-desktop-v/actions/runs/48961201937/job/150592994088)では音量出力から約1.416秒で再オープンと履歴更新まで完了した。初回の一覧のフォーカス状態、マウスイベントの順序、クリックの破棄理由は特定できない。

## 試験で確認する境界

[固定版 GUI のイベント処理](https://github.com/vlang/gui/blob/3893fbf085a687fe57c03f493675bb53ed7399d5/window_event.v#L14-L22)はフォーカスがない間の左クリックを無視する。試験用の [Desktop.click](../tests/standard_vod/windows_presentation.py#L58) は対象ウィンドウにマウスメッセージを直接送る。

[再オープン試験](../tests/standard_vod/windows_watch_stream_gui.py#L36)では、Windows の前面ウィンドウと、試験ビルドの一覧が記録する GUI のフォーカス状態を照合してから1回だけクリックする。フォーカス、対象のサムネイルからの再生要求、子の起動で従来の12秒を共有する。失敗時は段階と各件数を出す。直前の再生ログを退避し、新しい PID、再生時刻の進行、履歴の更新と再起動後の読み込みを要求する。

## 再現条件

[Windows 検証専用の比較スクリプト](https://github.com/sh4869221b/niconico-desktop-v/blob/77c050b511522781b40486f309640c05e574a34f/tests/standard_vod/windows_reopen_ab.py)と[実行手順](https://github.com/sh4869221b/niconico-desktop-v/blob/77c050b511522781b40486f309640c05e574a34f/.github/workflows/v-gui-player.yml)を参照。GitHub ホストの Windows 2022 上で V 0.5.3、D3D11、Media Foundation、生成した合成 HLS とループバック応答を使う。同じ実行ファイルと生成済み素材を用い、ケースごとに一覧と保存先とサーバーを作り直す。

- 通常の比較は即時送信とフォーカス確認を順に A/B、B/A、A/B で行う。両方で同じ履歴・再生検査を行う。共通の試験用フォーカス記録や読み取り処理が時間に影響するため、3対から失敗率は推定できない。
- 通知順の対照では合成一覧だけに WM_KILLFOCUS を送り、GUI のフォーカス解除を観測する。即時送信側はクリック後の WM_SETFOCUS の受理を区切りとして、2回目の再生要求・起動・配信要求がないことを検査する。確認側はフォーカス未復帰の観測後に WM_SETFOCUS を届け、1回のクリックで再生から履歴まで確認する。Windows 自身が前面を切り替えるタイミングや利用者の実際のマウス操作はこの対照では測れない。

## 結果

[Windows 実行 48963278542](https://github.com/sh4869221b/niconico-desktop-v/actions/runs/48963278542/job/150597211568) で通常の6試行はすべてクリック前に一覧が前面にあり、GUI のフォーカスも戻っていた。A、B とも3回ずつ、再生要求2件、子プロセス2個、画質切替を含む配信許可4回、履歴更新と再起動後の読み込みを確認した。

通知順を制御した A は再生要求1件、子1個、許可3回のまま。B はフォーカスの受理を確認した後の1クリックで再生要求2件、子2個、許可4回に進んだ。これはフォーカス未復帰でも初回の失敗と同じ記録になり得ることを示す。元の実行で同じ順序が発生したかは不明。元の製品コードの再生、画質切替、入力処理を変更する根拠は得られなかった。
