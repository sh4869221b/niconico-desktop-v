module niconico

$if niconico_live_proxy ? {
	import net.http
	import net.urllib
	import os
}

$if niconico_live_proxy ? {
	// The Cloud runner can supply an anonymous HTTP CONNECT proxy for egress.
	fn proxy_smoke_fetch(config http.FetchConfig) !http.Response {
		mut proxy_url := os.getenv('https_proxy')
		if proxy_url == '' {
			proxy_url = os.getenv('HTTPS_PROXY')
		}
		u := urllib.parse(proxy_url) or { return error('Missing smoke test HTTP proxy') }
		if u.scheme != 'http' || proxy_url.contains('@') {
			return error('Smoke test requires an anonymous HTTP proxy')
		}
		mut proxied := config
		proxied.verify = os.getenv('SSL_CERT_FILE')
		proxied.proxy = http.new_http_proxy(proxy_url) or { return error('Invalid smoke test HTTP proxy') }
		return http.fetch(proxied)
	}
}

fn test_public_endpoints_with_synthetic_inputs() {
	$if niconico_live ? {
		mut c := new_client()
		$if niconico_live_proxy ? {
			c = Client{ fetch: proxy_smoke_fetch }
		}
		for mode in [SearchMode.keyword, .exact_tag] {
			results := c.search(SearchQuery{
				text:  'niconico-desktop-v-synthetic-smoke-29dca1'
				mode:  mode
				limit: 1
			})!
			assert results.total == 0
			assert results.videos.len == 0
		}
		popular := c.search(SearchQuery{
			text:  'niconico-desktop-v-synthetic-smoke-29dca1'
			sort:  .popular
			limit: 1
		})!
		assert popular.source == .public_catalog && popular.total == 0 && popular.videos.len == 0

		if _ := c.video_detail('sm999999999999') {
			assert false, 'synthetic video should be unavailable'
		} else {
			assert err is ServiceError && err.kind == .unavailable
		}

		const_missing_id := '2147483647'
		page := PageRequest{ size: 1 }
		posted := c.publisher_videos(const_missing_id, page)!
		assert posted.videos.items.len == 0
		series := c.publisher_series(const_missing_id, page)!
		assert series.items.len == 0
		if _ := c.publisher_mylists(const_missing_id, page) {
			assert false, 'synthetic publisher directory should be unavailable'
		} else {
			assert err is ServiceError && err.kind == .unavailable && err.status == 404
		}
		if _ := c.mylist(const_missing_id, page) {
			assert false, 'synthetic mylist should be unavailable'
		} else {
			assert err is ServiceError && err.kind == .unavailable && err.status == 404
		}
		if _ := c.series(const_missing_id, page) {
			assert false, 'synthetic series should be unavailable'
		} else {
			assert err is ServiceError && err.kind == .unavailable && err.status == 404
		}
	}
}
