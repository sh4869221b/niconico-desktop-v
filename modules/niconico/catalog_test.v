module niconico

import net.http
import net.urllib

const publisher_fixture = '{"meta":{"status":200},"data":{"totalCount":7,"items":[
	{"watchId":"sm987650011","essential":{"id":"sm987650011","title":"合成投稿",
		"registeredAt":"2025-02-03T04:05:06+09:00","duration":90,"count":{"view":7,"comment":0},
		"thumbnail":{"listingUrl":"https://nicovideo.cdn.nimg.jp/thumbnails/987650011/post"},
		"owner":{"id":987650099,"nickname":"合成投稿者","ownerType":"user"},
		"tag":{"items":[{"name":"空白 のあるタグ"},"日本語",{"name":"日本語"}]}}},
	{"watchId":"sm987650012","essential":{"title":"サムネイル制限","requireSensitiveMasking":true,
		"thumbnail":{"url":"https://nicovideo.cdn.nimg.jp/thumbnails/987650012/post"}}},
	{"watchId":"sm987650013","isPublic":false,"essential":{"title":"非公開フィクスチャ"}}]}}'

const mylists_fixture = '{"meta":{"status":200},"data":{"hasNext":true,"mylists":[
	{"id":987650021,"name":"合成マイリスト","isPublic":true,"itemsCount":2,"sampleItems":[
		{"video":{"thumbnail":{"url":"https://nicovideo.cdn.nimg.jp/thumbnails/987650021/post"}}}]},
	{"id":987650022,"name":"非公開フィクスチャ","isPublic":false},
	{"id":987650023,"name":"公開設定不明フィクスチャ"}]}}'

const mylist_fixture = '{"meta":{"status":200},"data":{"mylist":{
	"id":"987650021","name":"合成マイリスト","description":"合成の概要","totalItemCount":2,"hasNext":false,
	"owner":{"id":987650099,"name":"合成投稿者"},
	"items":[{"video":{"id":"sm987650011","title":"合成動画","tags":["A",{"name":"B"}]}},
		{"watchId":"sm987650012","video":null}]}}}'

const series_directory_fixture = '{"meta":{"status":200},"data":{"hasNext":false,"items":[
	{"id":"987650031","title":"合成シリーズ","thumbnailUrl":"https://img.cdn.nimg.jp/s/nicovideo/thumbnails/987650031/post"},
	{"id":987650032,"title":"非公開フィクスチャ","isPublic":false},
	{"id":"malformed","title":"不正なID"}]}}'

const series_fixture = '{"meta":{"status":200},"data":{"totalCount":4,
	"detail":{"id":"987650031","title":"合成シリーズ","description":"連続投稿","owner":{"id":"987650099","name":"合成投稿者"}},
	"items":[{"video":{"id":"so987650011","title":"合成シリーズ第1話","owner":{"id":"ch987650090","ownerType":"channel"}}},
		{"video":{"id":"so987650012","title":"非公開フィクスチャ","isPublic":false}}]}}'

fn fixture_catalog_fetch(config http.FetchConfig) !http.Response {
	assert (config.header.get_custom('X-Frontend-Id') or { '' }) == '6'
	assert (config.header.get_custom('X-Frontend-Version') or { '' }) == '0'
	u := urllib.parse(config.url)!
	assert u.scheme == 'https' && u.host == catalog_host
	q := u.query()
	assert (q.get('page') or { '' }) == '1'
	assert (q.get('sensitiveContents') or { '' }) == 'mask'
	body := match u.path {
		'/v3/users/987650099/videos' {
			assert (q.get('pageSize') or { '' }) == '3'
			assert (q.get('sortKey') or { '' }) == 'registeredAt'
			assert (q.get('sortOrder') or { '' }) == 'desc'
			assert (q.get('selectContentType') or { '' }) == 'long'
			publisher_fixture
		}
		'/v1/users/987650099/mylists' {
			assert (q.get('sampleItemCount') or { '' }) == '1'
			mylists_fixture
		}
		'/v2/mylists/987650021' {
			assert (q.get('sortKey') or { '' }) == ''
			assert (q.get('sortOrder') or { '' }) == ''
			mylist_fixture
		}
		'/v1/users/987650099/series' { series_directory_fixture }
		'/v2/series/987650031' { series_fixture }
		else { return error('unexpected fixture path') }
	}
	return http.Response{ status_code: 200, body: body }
}

fn test_publisher_and_collections_fetch_and_parse() {
	c := Client{ fetch: fixture_catalog_fetch }
	publisher := c.publisher_videos('987650099', PageRequest{ size: 3 })!
	assert publisher.publisher.name == '合成投稿者'
	assert publisher.videos.total? == 7
	assert publisher.videos.has_next
	assert publisher.videos.items.len == 3
	posted := publisher.videos.items[0].video?
	assert posted.posted_at == '2025-02-03T04:05:06+09:00'
	assert posted.tags? == ['空白 のあるタグ', '日本語']
	assert posted.thumbnail_url.ends_with('/post')
	masked := publisher.videos.items[1].video?
	assert masked.id == 'sm987650012'
	assert masked.thumbnail_masked && masked.thumbnail_url == ''
	assert publisher.videos.items[2].video == none

	mylists := c.publisher_mylists('987650099', PageRequest{})!
	assert mylists.has_next && mylists.items.len == 1
	assert mylists.items[0].id == '987650021'
	assert mylists.items[0].publisher?.id == '987650099'
	assert mylists.items[0].thumbnail_url.ends_with('/post')
	mylist := c.mylist('987650021', PageRequest{})!
	assert mylist.mylist.description == '合成の概要'
	assert mylist.mylist.item_count? == 2
	assert mylist.videos.items[0].video?.tags? == ['A', 'B']
	assert mylist.videos.items[1].video == none
	assert !mylist.videos.has_next

	series := c.publisher_series('987650099', PageRequest{})!
	assert !series.has_next && series.items.len == 1
	assert series.items[0].id == '987650031'
	assert series.items[0].thumbnail_url.ends_with('/post')
	detail := c.series('987650031', PageRequest{ size: 2 })!
	assert detail.series.title == '合成シリーズ'
	assert detail.series.publisher?.id == '987650099'
	assert detail.videos.has_next
	assert detail.videos.items[0].video?.publisher?.kind == .channel
	assert detail.videos.items[1].video == none
}

fn test_collection_access_and_invalid_requests() {
	c := Client{
		fetch: fn (_ http.FetchConfig) !http.Response {
			assert false, 'invalid input must be rejected before network access'
			return http.Response{}
		}
	}
	if _ := c.publisher_videos('me', PageRequest{}) {
		assert false
	} else {
		assert err is ServiceError && err.kind == .invalid_input
	}
	if _ := c.series('987650031', PageRequest{ page: 0 }) {
		assert false
	} else {
		assert err is ServiceError && err.kind == .invalid_input
	}

	if _ := parse_mylist('{"meta":{"status":200},"data":{"mylist":{"isPublic":false,"items":[]}}}',
		'987650021', PageRequest{}) {
		assert false
	} else {
		assert err is ServiceError && err.kind == .unavailable
	}
	if _ := parse_series('{"meta":{"status":200},"data":{"detail":{"isPublic":false},"items":[]}}',
		'987650031', PageRequest{}) {
		assert false
	} else {
		assert err is ServiceError && err.kind == .unavailable
	}
	if _ := parse_mylist('{"meta":{"status":403},"data":"fixture-sensitive-data"}',
		'987650021', PageRequest{}) {
		assert false
	} else {
		assert err is ServiceError && err.kind == .access_denied && err.status == 403
		assert !err.msg().contains('fixture')
	}
	if _ := parse_publisher_videos('{"meta":{"status":200},"data":{}}',
		'987650099', PageRequest{}) {
		assert false
	} else {
		assert err is ServiceError && err.kind == .invalid_response
	}
}

fn test_popular_uses_anonymous_catalog_ranking() {
	c := Client{
		fetch: fn (config http.FetchConfig) !http.Response {
			u := urllib.parse(config.url)!
			assert u.host == catalog_host && u.path == '/v2/search/video'
			assert config.cookies.len == 0
			q := u.query()
			assert (q.get('tag') or { '' }) == '合成 タグ&+%'
			assert q.get('keyword') == none
			assert (q.get('page') or { '' }) == '2'
			assert (q.get('sortKey') or { '' }) == 'hot'
			assert (q.get('sortOrder') or { '' }) == 'none'
			assert (q.get('sensitiveContents') or { '' }) == 'mask'
			return http.Response{
				status_code: 200
				body:        '{"meta":{"status":200},"data":{
			"totalCount":10,"hasNext":true,"items":[
			{"id":"sm987650011","title":"合成動画","requireSensitiveMasking":true,
			"thumbnail":{"url":"https://nicovideo.cdn.nimg.jp/thumbnails/987650011/post"}}]}}'
			}
		}
	}
	result := c.search(SearchQuery{
		text:   '合成 タグ&+%'
		mode:   .exact_tag
		sort:   .popular
		offset: 2
		limit:  2
	})!
	assert result.total == 10
	assert result.next_offset? == 4
	assert result.source == .public_catalog
	assert result.videos[0].thumbnail_masked
	assert result.videos[0].thumbnail_url == ''
}
