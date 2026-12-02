# ニコニコ公開メタデータ

`Client` は匿名の読み取り専用クライアントです。呼び出しは同期なので、UI からはワーカーで実行します。タイトル、説明、タグ、公開日時、サムネイル URL と取得できる件数を V の型で返します。既定のデスクトップ UI は公式検索の `search_snapshot` と `snapshot_video` を使い、概要をプレーンテキストで表示します。 [公開サービスの対応範囲](../../docs/public-service-contract.md)

| 公開メソッド | 取得元と契約 |
| --- | --- |
| `search_snapshot` の7つの計数・日時順 | [公式スナップショット検索 v2](https://site.nicovideo.jp/search-api-docs/snapshot) の `GET /api/v2/snapshot/video/contents/search`。キーワードはタイトル・説明・タグを対象にし、タグ検索は `tagsExact` にフレーズを渡します。 |
| `snapshot_video` | 公式スナップショット検索 v2 の `contentId` 完全一致。索引にない動画は `.snapshot_miss` を返します。 |
| `search` の `.popular` | `nvapi.nicovideo.jp/v2/search/video` の匿名カタログ。Web と同じ `hot` を使います。昇降順の指定がないため既定の `.descending` を渡します。offset は limit の整数倍です。 |
| `video_detail` | `ext.nicovideo.jp/api/getthumbinfo/{video_id}` の従来の匿名 XML。投稿者またはチャンネル、ロケールが日本語のタグ、投稿日時などを含みます。 |
| `publisher_videos` | `nvapi.nicovideo.jp/v3/users/{id}/videos`。投稿者 ID、公開の通常動画、応答に含まれる投稿者名を取得します。 |
| `publisher_mylists` と `mylist` | `nvapi.nicovideo.jp/v1/users/{id}/mylists` と `/v2/mylists/{id}`。詳細は作成者の既定順です。 |
| `publisher_series` と `series` | `nvapi.nicovideo.jp/v1/users/{id}/series` と `/v2/series/{id}`。詳細はサーバーが返した動画順です。 |

スナップショット検索は投稿日時、再生数、最終コメント日時、いいね数、コメント数、マイリスト登録数、再生時間の昇順と降順を扱います。検索は `SearchPage.source` で取得元を識別できます。スナップショットは日次更新です。「あなたへのおすすめ」はユーザー別の条件が確認できるまで `.unsupported_sort` を返します。

カタログと従来 XML のメソッドは既存の互換・診断経路です。公開の開発者向け仕様を確認できたのはスナップショット検索です。2026年12月2日の合成入力で確認した現行カタログは Web のフロントエンド ID とバージョンを要求しました。この識別子は Cookie や利用者の認証情報を伴いません。権限エラー・公開範囲・廃止などで応答が変わったときはエラーを返します。既存 MyGo 版は対応機能の照合に使い、実装は V で新規に作成しました。[機能参照](https://github.com/sh4869221b/niconico-desktop-mygo)

## 統合

ルートから V の探索パスに `./modules` を含めて `import niconico` を使います。モジュール外からは `new_client()` を使用します。

```v
import niconico

fn find_videos(text string, mode niconico.SearchMode, offset int) !niconico.SearchPage {
	client := niconico.new_client()
	return client.search_snapshot(niconico.SearchQuery{
		text:   text
		mode:   mode
		sort:   .posted_at
		offset: offset
		limit:  32
	})
}
```

- 初回は offset に `0` を渡します。キーワードは `.keyword`、タグクリック時は `.exact_tag` とタグ名を渡します。`next_offset` がある場合は、同じ条件と件数で次の検索を呼び出せます。公開コレクションの `PageRequest.page` は1始まりです。`Page.total` はサービスが総数を返した場合に設定されます。
- `VideoSlot.video` が `none` の位置は取得不能な項目です。コメント数のゼロと未提供を区別します。
- `parse_resource` は動画 ID と対応する公式の HTTPS 共有 URL を受け取り、リソース種別と ASCII ID を返します。共有 URL のクエリ・フラグメントは捨てます。API 呼び出しには検証済み ID と固定の URL を使用します。
- `Video.thumbnail_url` は既知の画像 CDN とパスを検証した公開 URL です。画像を取得する側でも URL 制約、証明書検証、リダイレクト制限、受信量・画像寸法の上限を適用します。公開カタログがマスクを要求した画像は空 URL になります。
- `ServiceError.kind` で入力、並べ替え、アクセス拒否、取得不能、通信、応答形式、レート制限を判定できます。`status` は HTTP または API にステータスがある場合に使えます。

### 取得元ごとの表示項目

| 項目 | スナップショット検索 v2 | 匿名カタログと動画詳細 |
| --- | --- | --- |
| タグ | `tags` は空白区切りです。`tagsExact` は検索対象の指定に使います。 | カタログのタグは複数形式を取り、旧 XML ではロケール別の `tag` 要素です。 |
| 投稿日時 | `startTime` は ISO 8601 形式で、フィールドに値がない場合は `null` になり得ます。 | カタログは `registeredAt`、旧 XML は `first_retrieve` です。 |
| サムネイル | `thumbnailUrl` は値がない場合に `null` になり得ます。 | カタログは画像サイズ別 URL やマスク指定を返すことがあり、旧 XML は `thumbnail_url` です。 |

`Video.tags` の `none` は未提供、空配列は提供されたタグ項目に表示できるタグがなかった状態です。スナップショット行の `Video.snapshot_fields` は投稿日時・最終コメント日時・サムネイルについて、キーの欠落や `null` を `.unavailable`、明示的な空文字を `.empty`、値ありを `.present` として返します。既知の CDN とパスの条件を満たさなかった URL は `.rejected` になり、表示用 URL は空のままです。カタログのマスク指定は `thumbnail_masked` を参照します。日時の値は API の表記を保持します。[公式フィールド仕様](https://site.nicovideo.jp/search-api-docs/snapshot#2-%E3%83%95%E3%82%A3%E3%83%BC%E3%83%AB%E3%83%89%E4%BB%95%E6%A7%98)

## セッションと Cookie

`new_session_boundary()` は `.unavailable` を返す未接続の実装です。UI と将来の正規セッション提供元の接点は `SessionBoundary` の状態と消去操作です。公開 `Client` のリクエスト型に認証情報の入力はなく、応答の Cookie ヘッダーは再利用しません。3xx はそこで終了し、401・403 も匿名のまま返します。エラーには URL、検索語、応答本文、ヘッダーを含めません。公開通信は V 標準の `net.http` の TLS 検証を使用します。

正規のログイン連携は、サービスがデスクトップクライアント向けに許容する認可方式、スコープ、コールバックを確認してから設計を確定します。Cookie が必要な方式では、認証トランスポートが専用のメモリ内保管領域を所有します。公式に必要と確認した HTTPS ホスト・ポート・パスにのみ送信し、Cookie のドメインとパスは狭く制限します。Secure と HttpOnly、期限、失効を確認し、クライアント側の永続化は既定で無効にします。外部リダイレクトでは認証ヘッダーの付与を行いません。ログアウトや期限切れで Cookie を破棄します。第三者への送信、公開クライアントへの混入、ログやクラッシュレポートへの流出を主な脅威とし、正規方式が決まった後に合成の宛先・Cookie・期限で検証します。Windows の TLS 信頼ストアとホスト名検証は実機で確認します。

## 検証

現行の CI と匿名スモークには V 0.5.2 `7647ce1c6fad63b5578bc07883139906de74b2f8` を使用します。

```sh
v test modules/niconico
v -os windows -check -shared modules/niconico
v -d niconico_live_snapshot modules/niconico/live_test.v
# Cloud の匿名 CONNECT プロキシ経由
v -d niconico_live_snapshot -d niconico_live_proxy modules/niconico/live_test.v
```

通常のテストはネットワークを使いません。既存の合成テストに、欠落、`null`、空、値あり、拒否された画像 URL を区別するフィクスチャを追加しました。定型の匿名スモークは公式検索だけを対象とします。

データ入りのスモークは `v -d niconico_live_snapshot modules/niconico/live_test.v` で別に有効にできます。Cloud では `-d niconico_live_proxy` を追加します。2026年12月2日、公式イベントページ掲載の動画を `contentId` フィルタで1件に絞り、公式スナップショット検索で HTTP 200、API 200、1件の解析に成功しました。タグ、投稿日時、検証済みサムネイル URL に値がありました。応答本文の保存や画像の取得は行っていません。カタログ・旧 XML のデータ入りの応答形は合成フィクスチャで確認しています。[ニコニコ超会議2025の公式企画ページ](https://chokaigi.jp/2025/plan/odottemita/)
