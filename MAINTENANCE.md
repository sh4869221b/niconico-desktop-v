# 保守範囲（提案）

2026-12-24 時点の既定ブランチ `undefined` と未解決Issueを確認。関連Issue: #4。

## 位置付け

**実験（VによるWindows再生とGUI検証）** を現状の資料・実装・検証結果に基づく保守上の提案とする。

READMEはVの非公式ネイティブクライアントとして、Windows x64 Media FoundationのローカルMP4／正規視聴許可付き配信、公式WebView2ログイン、動画検索・一覧・コメントを実験し、Linux x64は検索／一覧と合成fixtureを確認する旨を記録。

## 保守対象・対象外

既存のWindows Media Foundation／GUI再生、正規ログイン・ゲスト経路、合成HLS、ローカルファイルと検索等の比較を検証対象とする。ネイティブ検索と動画再生の実験は通常版への無条件移植と区別し、新しい認証方式・未許可アクセス・Linux再生対応を勝手に追加しない。既存PR #1 のFFmpegソフトウェア試験は別の変更であり、本資料では採否や状態を変えない。

## 依存更新

`v.mod` と `tools/toolchain/development.py` 等の固定ツールチェーン・UI依存を維持。新しいV/compiler/GUIへ追従する場合は現行のWindows/Linux比較を再検証する。自動更新設定は確認できない。

## CI・再検証

現行 `v-ci-smoke.yml`（Linux／Windowsネイティブsmoke）、`v-gui-player.yml`（main向けPRでWindowsプレーヤー等）、`v-media-foundation.yml`（特定の実験ブランチpushのみ）を維持。後者を通常のPRで実行される必須検証とみなさない。READMEの通常・隔離・ローカル起動手順と合成MP4/HLSを使用し、ライブサービスへのアクセスや実機GPU性能は別検証とする。

今回の変更は保守範囲を文書化するだけであり、実装・依存更新設定・CI設定・リリース・アーカイブ・他Issueの状態は変更しない。新しい機能開発や終了を確定するには個別の判断を必要とする。
