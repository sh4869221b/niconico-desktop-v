# ライブラリモデル

保存済み検索、マイリスト・投稿者・シリーズなどの登録、動画の前回視聴日時をローカルに保持する V モジュールです。UI は書き込み後に返されるスナップショットで表示を更新できます。

## UI から使う

V の探索パスに `./modules` を追加します。`load` と更新メソッドはファイルにアクセスするため、UI のワーカーから呼び出せます。

```v
import librarymodel

fn restore_library() !librarymodel.Snapshot {
	store := librarymodel.open_store(librarymodel.default_directory()!)!
	return store.load()
}
```

- `SavedSearch.key` に検索語、キーワード・タグの種別、ソート基準、昇降順を保存します。`key.query()` は先頭ページを検索する `niconico.SearchQuery` を返します。検索条件を変えた登録は別項目です。
- `Bookmark.target` は `niconico.Resource` です。種別と正規 ID の組が登録の識別子で、同じ表示名を持つ別の項目も登録できます。空の表示名で同じ項目を保存した場合、既存の表示名を保持します。
- `VideoVisit.watched_at_ms` は Unix エポックからのミリ秒です。`record_visit` で現在の視聴を記録し、`Snapshot.last_viewed(video_id)` で復元します。今回の視聴を記録する前に取得すれば、前回の時刻を表示できます。遅れて届いた古い視聴時刻は最新値を上書きしません。
- 概要欄から切り出した単独のトークンを `parse_destination` に渡すと、アプリ内遷移用の `Resource` が得られます。正規動画 ID、`mylist/ID・user/ID・series/ID`、既知の公式 HTTPS 共有リンクに対応します。保存するのは検証済みの種別と ID です。共有リンクのクエリとフラグメントは破棄します。

## 保存と競合

Windows の既定先は `%LOCALAPPDATA%\NiconicoDesktopV\library.json` です。`LOCALAPPDATA` が空の場合はホーム配下の `AppData\Local` を使います。Windows ではドライブ付きの絶対パスを受理し、予約名、ネットワーク共有の UNC 表記、デバイスパス、代替ストリーム表記を拒否します。Unix 系の既定先は `XDG_DATA_HOME` または `~/.local/share` の `niconico-desktop-v/library.json` です。[Windows のパス仕様](https://learn.microsoft.com/en-us/windows/win32/fileio/naming-a-file)

保存形式はバージョン1の UTF-8 JSON です。検索と登録は各500件、視聴履歴は新しい順に100件、ファイルは2 MiBまでです。ファイルの欠落時は空のスナップショットを返します。破損、未知・重複キー、未対応バージョンでは読み込みと更新を中断し、元のファイルを残します。旧クライアントのファイルを取り込むときは別途変換が必要です。

操作中は固定名の空ロックファイルで排他し、最新の保存内容を読んでから変更します。保存先と同じディレクトリに一時ファイルを排他作成し、全量書き込み、フラッシュ、クローズがすべて成功してから本体を置き換えます。Windows の置換は UTF-16 の `MoveFileExW` で行い、別ボリュームへのコピーは許可しません。Unix 系では `fsync` と同一ディレクトリの `rename` を使います。V のファイル操作から OS API を呼び出します。[MoveFileExW](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-movefileexw) [FlushFileBuffers](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-flushfilebuffers)

## 検証

```sh
v -path '@vlib|@vmodules|./modules' test modules/librarymodel
v -path '@vlib|@vmodules|./modules' -os windows -check -shared modules/librarymodel
```

合成データで保存・再起動時の復元、同一 ID と同名項目、破損時の元ファイル保持、排他中の更新、失敗した置換、日本語と空白を含むパスを検証します。Linux では16個の独立プロセスで保存した全16件を別プロセスから復元し、Windows x64 向けの実行ファイルもクロスビルドしました。Windows 実行時のファイル共有と電源断からの復旧は実機検証が必要です。
