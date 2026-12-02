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

fn test_snapshot_field_states_for_missing_null_empty_present_and_rejected_values() {
	body := '{"meta":{"status":200,"totalCount":5},"data":[
		{"contentId":"sm987650011","title":"欠落"},
		{"contentId":"sm987650012","title":"null","tags":null,"startTime":null,"lastCommentTime":null,"thumbnailUrl":null},
		{"contentId":"sm987650013","title":"空","tags":"","startTime":"","lastCommentTime":"","thumbnailUrl":""},
		{"contentId":"sm987650014","title":"値あり","tags":"合成 タグ","startTime":"2025-01-02T03:04:05+09:00",
		 "lastCommentTime":"2025-01-03T03:04:05+09:00","thumbnailUrl":"https://nicovideo.cdn.nimg.jp/thumbnails/987650014/fixture"},
		{"contentId":"sm987650015","title":"別ホスト","thumbnailUrl":"https://example.invalid/thumbnails/987650015/fixture"}]}'
	page := parse_snapshot(body, SearchQuery{})!
	assert page.videos.len == 5
	for i in 0 .. 2 {
		v := page.videos[i]
		states := v.snapshot_fields?
		assert v.tags == none
		assert v.posted_at == '' && states.posted_at == .unavailable
		assert v.last_comment_at == '' && states.last_comment_at == .unavailable
		assert v.thumbnail_url == '' && states.thumbnail_url == .unavailable
	}
	empty := page.videos[2]
	assert empty.tags? == []string{}
	assert empty.posted_at == '' && empty.snapshot_fields?.posted_at == .empty
	assert empty.last_comment_at == '' && empty.snapshot_fields?.last_comment_at == .empty
	assert empty.thumbnail_url == '' && empty.snapshot_fields?.thumbnail_url == .empty
	present := page.videos[3]
	assert present.tags? == ['合成', 'タグ']
	assert present.posted_at != '' && present.snapshot_fields?.posted_at == .present
	assert present.last_comment_at != '' && present.snapshot_fields?.last_comment_at == .present
	assert present.thumbnail_url.ends_with('/fixture')
	assert present.snapshot_fields?.thumbnail_url == .present
	rejected := page.videos[4]
	assert rejected.thumbnail_url == '' && rejected.snapshot_fields?.thumbnail_url == .rejected
	assert !rejected.thumbnail_masked
}

fn test_exact_snapshot_video_uses_only_the_documented_index() {
	client := Client{
		fetch: fn (config http.FetchConfig) !http.Response {
			u := urllib.parse(config.url)!
			assert u.scheme == 'https' && u.host == snapshot_host && u.path == snapshot_path
			assert config.method == .get && config.validate && !config.allow_redirect
			assert config.user_agent == app_name
			assert config.header.get_custom('X-Frontend-Id') == none
			assert config.header.get_custom('Authorization') == none
			assert config.header.get_custom('Cookie') == none
			q := u.query()
			assert config.url.ends_with('&q=')
			assert q.get('targets') == none
			assert (q.get('filters[contentId][0]') or { '' }) == 'sm987650001'
			assert (q.get('_sort') or { '' }) == '-startTime'
			assert (q.get('_offset') or { '' }) == '0'
			assert (q.get('_limit') or { '' }) == '1'
			assert (q.get('_context') or { '' }) == app_name
			assert (q.get('fields') or { '' }).contains('contentId,title,description')
			return http.Response{
				status_code: 200
				body:        '{"meta":{"status":200,"totalCount":1},"data":[{"contentId":"sm987650001","title":"合成動画","tags":"合成","startTime":"2025-01-02T03:04:05+09:00"}]}'
			}
		}
	}
	video := client.snapshot_video('sm987650001')!
	assert video.id == 'sm987650001' && video.title == '合成動画'
	assert video.tags? == ['合成']
	assert video.snapshot_fields?.posted_at == .present
}

fn test_snapshot_video_distinguishes_misses_denials_and_bad_responses() {
	for fixture in [
		http.Response{
			status_code: 200
			body:        '{"meta":{"status":200,"totalCount":0},"data":[]}'
		},
		http.Response{
			status_code: 403
		},
		http.Response{
			status_code: 429
		},
		http.Response{
			status_code: 302
		},
		http.Response{
			status_code: 200
			body:        '{"meta":{"status":200,"totalCount":1},"data":[{"contentId":"sm987650002","title":"別の動画"}]}'
		},
		http.Response{
			status_code: 200
			body:        '{"meta":{"status":200,"totalCount":0},"data":[{"contentId":"invalid"}]}'
		},
		http.Response{
			status_code: 200
			body:        '{"meta":{"status":200,"totalCount":1},"data":[]}'
		},
	] {
		client := Client{
			fetch: fn [fixture] (config http.FetchConfig) !http.Response {
				assert config.url.starts_with('https://${snapshot_host}${snapshot_path}?')
				assert !config.allow_redirect
				return fixture
			}
		}
		expected := match fixture.status_code {
			403 {
				ErrorKind.access_denied
			}
			429 {
				.rate_limited
			}
			302 {
				.service
			}
			else {
				if fixture.body.ends_with('"totalCount":0},"data":[]}') {
					ErrorKind.snapshot_miss
				} else {
					ErrorKind.invalid_response
				}
			}
		}

		if _ := client.snapshot_video('sm987650001') {
			assert false, 'unexpected video'
		} else {
			assert err is ServiceError && err.kind == expected
		}
	}
}

fn test_snapshot_rejects_invalid_id_and_experimental_sort_before_http() {
	client := Client{
		fetch: fn (_ http.FetchConfig) !http.Response {
			panic('Unexpected network request')
		}
	}
	for id in ['', 'sm0987650001', 'https://nico.ms/sm987650001', 'sm987650001?x=1'] {
		if _ := client.snapshot_video(id) {
			assert false
		} else {
			assert err is ServiceError && err.kind == .invalid_input
		}
	}
	if _ := client.search_snapshot(SearchQuery{ text: '合成', sort: .popular }) {
		assert false
	} else {
		assert err is ServiceError && err.kind == .unsupported_sort
	}
}
