# Windows の検索欄と日本語入力

基点は `508b165ac27aa4d39b950aedd773d33e8473aff9` です。通常版とゲスト版は同じ [検索欄](../cmd/niconico-desktop-v/gui_catalog_d_gui_player.v) を使います。ゲスト版は引き続き起動ごとにプロファイルを分離し、ログインとライブラリの保存を無効にします。クリップボードは Windows の共有機能です。

## 入力経路

- V 0.5.3 の [Win32 Sokol](https://github.com/vlang/v/blob/c53fad065b549fcb50406f59aeea1b1c320541af/thirdparty/sokol/sokol_app.h#L10416-L10452) は Ctrl の状態を GetKeyState から取得し、32 未満の文字を除外します。[gg](https://github.com/vlang/v/blob/c53fad065b549fcb50406f59aeea1b1c320541af/vlib/gg/gg.c.v#L626-L653) の文字イベント補完は Backspace、Tab、Enter、Delete が対象です。
- 固定した公式 GUI の [入力処理](https://github.com/vlang/gui/blob/3893fbf085a687fe57c03f493675bb53ed7399d5/view_input.v#L1146-L1190) は Ctrl+V の文字コード 22 を待ちます。[クリップボード処理](https://github.com/vlang/gui/blob/3893fbf085a687fe57c03f493675bb53ed7399d5/view_text_xtra.v#L548-L584) には Windows でも DISPLAY または WAYLAND_DISPLAY を要求する判定があります。ゲスト版の環境にこれらは含まれません。
- [Windows 用差分](../tools/toolchain/gui-windows-input.patch) は、フォーカス中のテキスト欄が処理しなかった Ctrl+A、Ctrl+C、Ctrl+V に限り、従来の文字イベント処理を呼びます。Windows では上記の表示環境変数を要求せず V の標準クリップボードを使います。追加の入力フックや IME 設定変更はありません。
- [GUI の IME オーバーレイ](https://github.com/vlang/gui/blob/3893fbf085a687fe57c03f493675bb53ed7399d5/ime.v#L24-L36) は macOS 用です。Windows では [WM_IME_CHAR](https://learn.microsoft.com/en-us/windows/win32/intl/wm-ime-char)、WM_CHAR、[Unicode キー入力](https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-keybdinput) をそれぞれ検査します。変換候補ウィンドウ、未確定文字列、確定の Enter、特定ツールの送信方法は別途確認が必要です。

## 再現

「合成タグ」は V 0.5.3 では表示幅が 8、文字配列の要素数が 4 です。GUI が選択範囲の末尾とコピーの検査に表示幅を使っていたため、全選択後の置換に失敗したりコピー時に配列を範囲外で切り出したりすることがありました。選択とコピーの境界をカーソルと同じ rune 単位にそろえます。Linux では一時配置した GUI 内で [選択範囲の試験](../tests/toolchain/guest_query_selection.v.in) を実行します。システムのクリップボードを使わず、半角・日本語・混在・絵文字・結合文字を検査します。

既存のコンパイラ配置を上書きせず、`python -B tools/toolchain/development.py --root .toolchain/gui-input setup --gui-player` で新しい配置を作成します。Windows の GUI ビルドでは差分が適用済みか確認します。

[Windows 試験](../tests/standard_vod/windows_visitor_input.py) は GitHub が提供する使い捨ての Windows x64 ランナーに限定しています。各ケースで専用の起動プログラムと空のゲスト環境を使い、通信を合成応答に限定します。通常の文字、IME の確定結果、Unicode キー入力、Ctrl+V、全選択して貼り付け、コピー後の再貼り付けで同じ日本語タグを照合します。検索ボタンを押す前に要求が出ず、押した後に正しい語句で一度だけ結果が得られることを確認します。試験プログラムはクリップボードの内容を読み出さず、合成文字列を設定します。ログに入力文字列は記録しません。

[実機の確認手順](../tools/toolchain/gui-zip/README.md#日本語の入力を確認する) は検証 ZIP にも同梱します。

Win32 の Sokol はキーの判別にスキャンコードを使います。Ctrl 操作はスキャンコード付きの SendInput で必ず試験します。別にスキャンコードを持たない仮想キーだけを送り、Ctrl+V と認識された場合には同じ結果を要求します。未認識の場合はそのことを区別して記録します。これは特定の自動操作ツールの内部動作を推測するものではありません。
