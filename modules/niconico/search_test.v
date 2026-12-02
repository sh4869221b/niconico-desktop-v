module niconico

import net.http
import net.urllib

const search_fixture = '{"meta":{"status":200,"totalCount":12},"data":[
	{"contentId":"sm987650001","title":"合成動画","description":"合成メタデータ",
	 "tags":"合成タグ  別タグ 合成タグ","startTime":"2025-01-02T03:04:05+09:00",
	 "thumbnailUrl":"https://nicovideo.cdn.nimg.jp/thumbnails/987650001/987650001.fixture",
	 "lengthSeconds":100,"viewCounter":5000000000,"commentCounter":0,"likeCounter":null,
	 "mylistCounter":3,"userId":987650001,"channelId":null},
	{"contentId":"so987650002","title":"合成チャンネル動画","thumbnailUrl":null,
	 "tags":null,"userId":null,"channelId":987650002},
	{"contentId":"nm987650003","title":"タグなし","tags":""},
	{"contentId":"invalid","title":"表示対象外"}]}'

fn test_search_request_and_nullable_metadata() {
	c := Client{
		fetch: fn (config http.FetchConfig) !http.Response {
			u := urllib.parse(config.url)!
			assert u.scheme == 'https' && u.host == snapshot_host && u.path == snapshot_path
			assert config.user_agent == app_name
			assert config.header.get_custom('X-Frontend-Id') == none
			q := u.query()
			assert (q.get('q') or { '' }) == '"合成 OR タグ &+% #?"'
			assert (q.get('targets') or { '' }) == 'tagsExact'
			assert (q.get('_sort') or { '' }) == '+lastCommentTime'
			assert (q.get('_offset') or { '' }) == '4'
			assert (q.get('_limit') or { '' }) == '4'
			assert (q.get('_context') or { '' }) == app_name
			assert (q.get('fields') or { '' }).contains('thumbnailUrl')
			assert q.len == 7
			return http.Response{ status_code: 200, body: search_fixture }
		}
	}
	res := c.search(SearchQuery{
		text:      '合成 OR タグ &+% #?'
		mode:      .exact_tag
		sort:      .last_comment_at
		direction: .ascending
		offset:    4
		limit:     4
	})!
	assert res.total == 12
	assert res.source == .snapshot
	assert res.next_offset? == 8
	assert res.videos.len == 3
	video := res.videos[0]
	assert video.id == 'sm987650001'
	assert video.tags? == ['合成タグ', '別タグ']
	assert video.posted_at == '2025-01-02T03:04:05+09:00'
	assert video.thumbnail_url.ends_with('.fixture')
	assert video.views? == 5_000_000_000
	assert video.comments? == 0
	assert video.likes == none
	assert video.publisher?.id == '987650001'
	assert res.videos[1].publisher?.kind == .channel
	assert res.videos[1].thumbnail_url == ''
	assert res.videos[1].tags == none
	assert res.videos[2].tags?.len == 0
}

fn test_keyword_and_supported_sort_matrix() {
	sorts := [SearchSort.posted_at, .views, .last_comment_at, .likes, .comments, .mylists, .duration]
	fields := ['startTime', 'viewCounter', 'lastCommentTime', 'likeCounter', 'commentCounter',
		'mylistCounter', 'lengthSeconds']
	for i, sort in sorts {
		query := snapshot_query(SearchQuery{ text: '合成 OR ダミー', sort: sort })!
		assert query['q'] == '合成 OR ダミー'
		assert query['targets'] == 'title,description,tags'
		assert query['_sort'] == '-' + fields[i]
		asc := snapshot_query(SearchQuery{ text: '合成', sort: sort, direction: .ascending })!
		assert asc['_sort'] == '+' + fields[i]
	}
	for sort in [SearchSort.popular, .recommended] {
		if _ := snapshot_query(SearchQuery{ text: '合成', sort: sort }) {
			assert false
		} else {
			assert err is ServiceError && err.kind == .unsupported_sort
		}
	}
}

fn test_invalid_search_and_pagination_limit() {
	for input in [SearchQuery{}, SearchQuery{ text: 'a', limit: 101 },
		SearchQuery{ text: 'a', offset: -1 }, SearchQuery{ text: 'a', offset: 100_001 },
		SearchQuery{ text: 'a\nb' }, SearchQuery{ text: 'a"b', mode: .exact_tag }] {
		if _ := snapshot_query(input) {
			assert false
		} else {
			assert err is ServiceError && err.kind == .invalid_input
		}
	}
	res := parse_snapshot('{"meta":{"status":200,"totalCount":200000},"data":[]}',
		SearchQuery{ text: 'a', offset: 100_000 })!
	assert res.next_offset == none
	assert res.videos.len == 0
}

fn test_search_rejects_missing_and_invalid_envelopes() {
	for body in ['{}', '{"meta":{"status":200},"data":[]}',
		'{"meta":{"status":200,"totalCount":3},"data":null}', 'invalid'] {
		if _ := parse_snapshot(body, SearchQuery{}) {
			assert false
		} else {
			assert err is ServiceError && err.kind == .invalid_response
		}
	}
}
