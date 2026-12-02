module niconico

import net.http

fn synthetic_public(config http.FetchConfig) {
	assert config.method == .get
	assert config.cookies.len == 0
	assert config.header.get(.cookie) == none
	assert config.header.get(.authorization) == none
	assert config.validate
	assert !config.allow_redirect
	assert config.max_retries == 1
	assert config.stop_receiving_limit == response_limit + 1
}

fn test_canonical_resources_and_rejected_targets() {
	urls := {
		'sm987650001':                                              'https://www.nicovideo.jp/watch/sm987650001'
		'https://nico.ms/nm987650001?share=demo#t=42':              'https://www.nicovideo.jp/watch/nm987650001'
		'https://nico.ms/series/987650001':                         'https://www.nicovideo.jp/series/987650001'
		'https://sp.nicovideo.jp/user/987650001':                   'https://www.nicovideo.jp/user/987650001/video'
		'https://www.nicovideo.jp/user/987650001/mylist':           'https://www.nicovideo.jp/user/987650001/mylist'
		'https://www.nicovideo.jp/user/987650001/series?dummy=yes': 'https://www.nicovideo.jp/user/987650001/series'
		'https://www.nicovideo.jp/user/987650001/series/987650002': 'https://www.nicovideo.jp/series/987650002'
		'https://www.nicovideo.jp/mylist/987650003':                'https://www.nicovideo.jp/mylist/987650003'
	}
	for input, canonical in urls {
		assert parse_resource(input)!.url()! == canonical
	}
	for input in ['', ' sm987650001', 'sm987650001 ', 'ＳＭ１２３', 'sm１２３', 'sm0',
		'sm0009', 'sm1234567890123', 'http://www.nicovideo.jp/watch/sm99',
		'https://www.nicovideo.jp:443/watch/sm99', 'https://www.nicovideo.jp@sample.invalid/watch/sm99',
		'https://www.nicovideo.jp.sample.invalid/watch/sm99', 'https://www.nicovideo.jp/watch/sm99%2f99',
		'https://www.nicovideo.jp/watch/sm99\\x', 'https://www.nicovideo.jp/my/mylist#/987650003',
		'https://www.nicovideo.jp/user/me/mylist', 'https://www.nicovideo.jp/user/42/../video'] {
		if _ := parse_resource(input) {
			assert false, input
		} else {
			assert err is ServiceError && err.kind == .invalid_input
		}
	}
}

fn test_thumbnail_policy() {
	assert thumbnail_url('http://nicovideo.cdn.nimg.jp/thumbnails/9/9.fixture') ==
		'https://nicovideo.cdn.nimg.jp/thumbnails/9/9.fixture'
	assert thumbnail_url('https://img.cdn.nimg.jp/s/nicovideo/thumbnails/9/9.fixture?v=1') != ''
	for input in ['https://nicovideo.cdn.nimg.jp.sample.invalid/thumbnails/9',
		'https://user@nicovideo.cdn.nimg.jp/thumbnails/9',
		'https://nicovideo.cdn.nimg.jp:443/thumbnails/9', 'https://nicovideo.cdn.nimg.jp/api/9',
		'https://nicovideo.cdn.nimg.jp/thumbnails/../9',
		'https://nicovideo.cdn.nimg.jp/thumbnails/%2E%2E/9',
		'https://nicovideo.cdn.nimg.jp/thumbnails/9#x'] {
		assert thumbnail_url(input) == '', input
	}
}

fn test_public_transport_refuses_redirect_and_discards_cookie() {
	mut session := new_session_boundary()
	assert session.status() == .unavailable
	session.clear()
	assert session.status() == .unavailable

	c := Client{
		fetch: fn (config http.FetchConfig) !http.Response {
			synthetic_public(config)
			assert config.url.starts_with('https://' + snapshot_host + snapshot_path + '?')
			mut header := http.Header{}
			header.add(.set_cookie, 'test_cookie=synthetic-value; Path=/; Secure; HttpOnly')
			header.add(.location, 'https://sample.invalid/only-a-fixture')
			return http.Response{ status_code: 302, header: header, body: 'fixture-sensitive-body' }
		}
	}
	for _ in 0 .. 2 {
		if _ := c.search(SearchQuery{ text: 'fixture-sensitive-query' }) {
			assert false
		} else {
			assert err is ServiceError && err.kind == .service && err.status == 302
			assert !err.msg().contains('fixture')
		}
	}
}

fn test_transport_errors_and_oversize_responses_are_sanitized() {
	c := Client{
		fetch: fn (_ http.FetchConfig) !http.Response {
			return error('fixture-sensitive-data')
		}
	}
	if _ := c.search(SearchQuery{ text: 'fixture-sensitive-query' }) {
		assert false
	} else {
		assert err is ServiceError && err.kind == .transport
		assert !err.msg().contains('fixture')
	}

	oversize := Client{
		fetch: fn (_ http.FetchConfig) !http.Response {
			return http.Response{ status_code: 200, body: 'a'.repeat(response_limit + 1) }
		}
	}
	if _ := oversize.video_detail('sm987650001') {
		assert false
	} else {
		assert err is ServiceError && err.kind == .invalid_response
	}
}

fn test_response_header_requires_identity_before_decompression() {
	mut allowed := ResponseHeader{}
	allowed.inspect('HTTP/1.1 200 OK\r\nContent-'.bytes(), 27)!
	assert !allowed.complete
	allowed.inspect('Encoding: identity\r\n\r\n{}'.bytes(), 50)!
	assert allowed.complete

	mut compressed := ResponseHeader{}
	if _ := compressed.inspect('HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\n\r\n'.bytes(), 44) {
		assert false, 'compressed response must be rejected before parsing'
	} else {
		assert err is ServiceError && err.kind == .invalid_response
	}
}
