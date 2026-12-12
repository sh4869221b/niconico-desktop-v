module niconico

import net.http
import net.urllib

const watch_fixture = '{"meta":{"status":200},"data":{
	"video":{"id":"sm987650001","title":"Synthetic watch"},
	"client":{"watchTrackId":"synthetic-track"},
	"media":{"domand":{"accessRightKey":"synthetic-key",
	"videos":[{"id":"high","isAvailable":true,"qualityLevel":30},
	          {"id":"restricted","isAvailable":false,"qualityLevel":99},
	          {"id":"low","isAvailable":true,"qualityLevel":10}],
	"audios":[{"id":"audio","isAvailable":true,"qualityLevel":10}]}},
	"comment":{"nvComment":{"server":"https://public.nvcomment.nicovideo.jp",
	"threadKey":"synthetic-thread","params":{"targets":[]}}}}}'

fn mock_watch(config http.FetchConfig) !http.Response {
	url := urllib.parse(config.url)!
	assert url.scheme == 'https' && !config.allow_redirect && config.validate
	assert (config.header.get(.accept) or { '' }) == '*/*'
	match url.host {
		'www.nicovideo.jp' {
			assert config.method == .get
			assert url.path == '/api/watch/v3_guest/sm987650001'
			assert config.header.get(.cookie) == none
			return http.Response{status_code: 200, body: watch_fixture}
		}
		'nvapi.nicovideo.jp' {
			assert config.method == .post
			assert url.path == '/v1/watch/sm987650001/access-rights/hls'
			assert config.header.get(.cookie) == none
			assert (config.header.get_custom('X-Access-Right-Key') or { '' }) == 'synthetic-key'
			assert config.data.replace(' ', '') == '{"outputs":[["low","audio"]]}'
			mut header := http.Header{}
			header.add(.set_cookie, 'domand_bid=synthetic-grant; Domain=.domand.nicovideo.jp; Path=/; Max-Age=60; Secure')
			return http.Response{
				status_code: 201
				header: header
				body: '{"meta":{"status":201},"data":{"contentUrl":"https://delivery.domand.nicovideo.jp/master.m3u8"}}'
			}
		}
		'public.nvcomment.nicovideo.jp' {
			assert config.header.get(.cookie) == none
			assert config.data.contains('synthetic-thread')
			return http.Response{
				status_code: 200
				body: '{"meta":{"status":200},"data":{"threads":[{"comments":[{"vposMs":500,"body":"Synthetic","userId":"synthetic-user","commands":["ue"]}]}]}}'
			}
		}
		else {
			return error('unexpected synthetic watch request')
		}
	}
}

fn test_guest_watch_requests_only_available_pairs_and_keeps_auth_separate() {
	client := WatchClient{fetch: mock_watch}
	source := client.authorize('sm987650001', '', .economy)!
	assert source.title == 'Synthetic watch'
	assert source.delivery_cookie == 'synthetic-grant'
	assert client.stream_comments(source)!.len() == 1

	watch := watch_envelope[WatchData](watch_fixture, false)!
	assert stream_outputs(watch.media.domand, .high) == [['high', 'audio']]
	assert stream_outputs(watch.media.domand, .auto) == [['low', 'audio'], ['high', 'audio']]
}

fn test_status_and_provider_expiry_are_distinct_from_forbidden_delivery() {
	assert watch_http_error(401, true).reason == .session_expired
	assert watch_http_error(401, false).reason != .session_expired
	assert watch_http_error(403, true).reason == .forbidden
	assert watch_http_error(403, false).reason == .forbidden
	expired := WatchClient{fetch: fn (config http.FetchConfig) !http.Response {
		assert config.url.ends_with('/v1/users/me')
		assert (config.header.get(.cookie) or { '' }) == 'user_session=synthetic-session'
		return http.Response{status_code: 401}
	}}
	assert expired.account_status('synthetic-session') == .signed_out
	forbidden := WatchClient{fetch: fn (_ http.FetchConfig) !http.Response {
		return http.Response{status_code: 403}
	}}
	assert forbidden.account_status('synthetic-session') == .unavailable
	active := WatchClient{fetch: fn (config http.FetchConfig) !http.Response {
		assert config.url.ends_with('/v1/users/me')
		return http.Response{status_code: 200, body: '{"meta":{"status":200},"data":{"id":123}}'}
	}}
	assert active.account_status('synthetic-session') == .signed_in
	assert active.account_status('') == .signed_out
}

fn fixture_status(http_status int, body string) SessionStatus {
	client := WatchClient{fetch: fn [http_status, body] (config http.FetchConfig) !http.Response {
		assert config.url.ends_with('/v1/users/me')
		if http_status == 0 {
			return error('offline fixture')
		}
		return http.Response{status_code: http_status, body: body}
	}}
	return client.account_status('synthetic-session')
}

fn test_account_check_needs_http_200() {
	ok := '{"meta":{"status":200},"data":{"id":123}}'
	assert fixture_status(200, ok) == .signed_in
	assert fixture_status(401, ok) == .signed_out
	for status in [0, 403, 503, 202, 206] {
		assert fixture_status(status, ok) == .unavailable
	}
}

fn test_account_check_needs_a_confirmed_nonempty_account() {
	assert fixture_status(200, '{"meta":{"status":401}}') == .signed_out
	assert fixture_status(200, '{"meta":{"status":200},"data":{}}') == .unavailable
	for status in [403, 503, 202, 206] {
		assert fixture_status(200, '{"meta":{"status":${status}},"data":{"id":123}}') == .unavailable
	}
}

fn test_hls_rewrite_uses_only_opaque_local_routes_and_keeps_delivery_expiry_separate() {
	client := WatchClient{fetch: fn (config http.FetchConfig) !http.Response {
		assert (config.header.get(.cookie) or { '' }) == 'domand_bid=synthetic-grant'
		if config.url.ends_with('/master.m3u8') {
			return http.Response{
				status_code: 200
				body: '#EXTM3U\n#EXT-X-MAP:URI="https://asset.domand.nicovideo.jp/v.cmfa?ticket=synthetic"\nv.m3u8\n'
			}
		}
		return http.Response{status_code: 410}
	}}
	mut relay := client.relay(AuthorizedStream{
		playlist: 'https://delivery.domand.nicovideo.jp/master.m3u8'
		delivery_cookie: 'synthetic-grant'
		delivery_path: '/'
	})!
	defer { relay.stop() }
	master := http.get(relay.url)!
	assert master.status_code == 200
	assert master.body.contains('http://127.0.0.1:')
	assert !master.body.contains('nicovideo.jp') && !master.body.contains('synthetic')
	variant := master.body.split_into_lines().last()
	assert http.get(variant)!.status_code == 410
	assert relay.failure() == .stream_url_expired
	assert account_action(.initial_playback, relay.failure(), .signed_in) == .none
	relay.stop()
	assert !relay.alive()
}

fn test_delivery_cookie_scope_requires_path_boundary() {
	assert cookie_path_matches('/watch/item', '/watch/item')
	assert cookie_path_matches('/watch/item', '/watch/item/32.m4s')
	assert !cookie_path_matches('/watch/item', '/watch/items/32.m4s')
	assert cookie_path_matches('/', '/watch/item')
}

fn test_expired_first_signed_watch_is_not_retried_as_a_guest() {
	client := WatchClient{fetch: fn (config http.FetchConfig) !http.Response {
		url := urllib.parse(config.url)!
		assert url.host == 'www.nicovideo.jp'
		assert url.path == '/api/watch/v3/sm987650001'
		assert (config.header.get(.cookie) or { '' }) == 'user_session=synthetic-session'
		return http.Response{status_code: 200, body: '{"meta":{"status":401}}'}
	}}
	if _ := client.authorize('sm987650001', 'synthetic-session', .auto) {
		assert false
	} else {
		assert err is WatchError && err.reason == .session_expired
		assert account_action(.initial_playback, err.reason, .signed_in) == .clear_and_offer_signin
	}
}

fn test_two_public_videos_keep_their_own_thread_source_and_result() {
	client := WatchClient{
		fetch: fn (cfg http.FetchConfig) !http.Response {
			assert cfg.header.get(.cookie) == none
			if cfg.url.contains('/api/watch/v3_guest/') {
				short := cfg.url.contains('/sm987650001?')
				assert short || cfg.url.contains('/sm987650002?')
				return http.Response{
					status_code: 200
					body:        if short {
						watch_fixture
					} else {
						watch_fixture.replace('sm987650001', 'sm987650002').replace('synthetic-thread', 'other-synthetic')
					}
				}
			}
			if cfg.url.ends_with('/v1/threads') {
				if cfg.data.contains('other-synthetic') {
					return http.Response{ status_code: 200, body: '{"meta":{"status":200},"data":{"threads":[{"comments":[]}]}}' }
				}
				assert cfg.data.contains('synthetic-thread')
				return http.Response{ status_code: 200, body: '{"meta":{"status":200},"data":{"threads":[{"comments":[{"vposMs":0,"body":"合成"}]}]}}' }
			}
			return mock_watch(http.FetchConfig{ ...cfg, url: cfg.url.replace('sm987650002', 'sm987650001') })
		}
	}
	a := client.authorize('sm987650001', '', .economy)!
	b := client.authorize('sm987650002', '', .economy)!
	assert client.comment_batch(b).report.state == .empty
	assert client.comment_batch(a).timeline.len() == 1
	assert client.comment_batch(b).timeline.len() == 0
}
