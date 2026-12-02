# ニコニコ公開メタデータ

`Client` は匿名の読み取り専用クライアントです。呼び出しは同期なので、UI からはワーカーで実行します。タイトル、説明、タグ、公開日時、サムネイル URL と取得できる件数を V の型で返します。本文は表示用テキストとして扱い、HTML として実行しません。

| 公開メソッド | 取得元と契約 |
| --- | --- |
| `search` の7つの計数・日時順 | [公式スナップショット検索 v2](https://site.nicovideo.jp/search-api-docs/snapshot) の `GET /api/v2/snapshot/video/contents/search`。キーワードはタイトル・説明・タグを対象にし、タグ検索は `tagsExact` にフレーズを渡します。 |
| `search` の `.popular` | `nvapi.nicovideo.jp/v2/search/video` の匿名カタログ。Web と同じ `hot` を使います。昇降順の指定がないため既定の `.descending` を渡します。offset は limit の整数倍です。 |
| `video_detail` | `ext.nicovideo.jp/api/getthumbinfo/{video_id}` の従来の匿名 XML。投稿者またはチャンネル、ロケールが日本語のタグ、投稿日時などを含みます。 |
| `publisher_videos` | `nvapi.nicovideo.jp/v3/users/{id}/videos`。投稿者 ID、公開の通常動画、応答に含まれる投稿者名を取得します。 |
| `publisher_mylists` と `mylist` | `nvapi.nicovideo.jp/v1/users/{id}/mylists` と `/v2/mylists/{id}`。詳細は作成者の既定順です。 |
| `publisher_series` と `series` | `nvapi.nicovideo.jp/v1/users/{id}/series` と `/v2/series/{id}`。詳細はサーバーが返した動画順です。 |

スナップショット検索は投稿日時、再生数、最終コメント日時、いいね数、コメント数、マイリスト登録数、再生時間の昇順と降順を扱います。検索は `SearchPage.source` で取得元を識別できます。スナップショットは日次更新です。「あなたへのおすすめ」はユーザー別の条件が確認できるまで `.unsupported_sort` を返します。

カタログと従来 XML はサービス運営者のホストにある匿名の公開データ取得先です。公開の開発者向け仕様を確認できたのはスナップショット検索です。2026年12月2日の合成入力で確認した現行カタログは Web のフロントエンド ID とバージョンを要求しました。この識別子は Cookie や利用者の認証情報を伴いません。権限エラー・公開範囲・廃止などで応答が変わったときはエラーを返します。既存 MyGo 版は対応機能の照合に使い、実装は V で新規に作成しました。[機能参照](https://github.com/sh4869221b/niconico-desktop-mygo)

## 統合

ルートから V の探索パスに `./modules` を含めて `import niconico` を使います。モジュール外からは `new_client()` を使用します。

```v
import niconico

fn find_videos(text string) !niconico.SearchPage {
	client := niconico.new_client()
	return client.search(niconico.SearchQuery{
		text: text
		sort: .posted_at
	})
}
```

- `next_offset` がある場合は、同じ条件と件数で次の検索を呼び出せます。公開コレクションの `PageRequest.page` は1始まりです。`Page.total` はサービスが総数を返した場合に設定されます。
- `VideoSlot.video` が `none` の位置は取得不能な項目です。コメント数のゼロと未提供を区別します。`Video.tags` の未提供と空配列も区別します。
- `parse_resource` は動画 ID と対応する公式の HTTPS 共有 URL を受け取り、リソース種別と ASCII ID を返します。共有 URL のクエリ・フラグメントは捨てます。API 呼び出しには検証済み ID と固定の URL を使用します。
- `Video.thumbnail_url` は既知の画像 CDN とパスを検証した公開 URL です。画像を取得する側でも URL 制約、証明書検証、リダイレクト制限、受信量・画像寸法の上限を適用します。公開カタログがマスクを要求した画像は空 URL になります。
- `ServiceError.kind` で入力、並べ替え、アクセス拒否、取得不能、通信、応答形式、レート制限を判定できます。`status` は HTTP または API にステータスがある場合に使えます。

## セッションと Cookie

`new_session_boundary()` は `.unavailable` を返す未接続の実装です。UI と将来の正規セッション提供元の接点は `SessionBoundary` の状態と消去操作です。公開 `Client` のリクエスト型に認証情報の入力はなく、応答の Cookie ヘッダーは再利用しません。3xx はそこで終了し、401・403 も匿名のまま返します。エラーには URL、検索語、応答本文、ヘッダーを含めません。公開通信は V 標準の `net.http` の TLS 検証を使用します。

正規のログイン連携は、サービスがデスクトップクライアント向けに許容する認可方式、スコープ、コールバックを確認してから設計を確定します。Cookie が必要な方式では、認証トランスポートが専用のメモリ内保管領域を所有します。公式に必要と確認した HTTPS ホスト・ポート・パスにのみ送信し、Cookie のドメインとパスは狭く制限します。Secure と HttpOnly、期限、失効を確認し、クライアント側の永続化は既定で無効にします。外部リダイレクトでは認証ヘッダーの付与を行いません。ログアウトや期限切れで Cookie を破棄します。第三者への送信、公開クライアントへの混入、ログやクラッシュレポートへの流出を主な脅威とし、正規方式が決まった後に合成の宛先・Cookie・期限で検証します。Windows の TLS 信頼ストアとホスト名検証は実機で確認します。

## 検証

V 0.5.2 `26dcf9e474007a845354d4c428431639796864dd` を使用しました。

```sh
v test modules/niconico
v -os windows -check -shared modules/niconico
v -d niconico_live test modules/niconico/live_test.v
# Codex Cloud の匿名 CONNECT プロキシ経由
v -d niconico_live -d niconico_live_proxy test modules/niconico/live_test.v
```

通常のテストはネットワークを使いません。明示して有効にする公開スモークは、存在しない合成の検索語・ID だけを使用します。キーワード・タグ・人気順の0件、公開の投稿・シリーズ一覧の空結果、存在しない投稿者のマイリスト一覧・動画・マイリスト・シリーズの応答を、Cloud の匿名 CONNECT プロキシ経由で確認しました。実在するメタデータを含む成功応答は合成フィクスチャで検証します。Cloud の匿名 CONNECT プロキシ経由では、必要に応じて `-d niconico_live_proxy` と環境の信頼 CA を使用できます。
