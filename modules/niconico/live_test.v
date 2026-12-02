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

fn test_public_snapshot_with_known_video() {
	$if niconico_live_snapshot ? {
		mut client := new_client()
		$if niconico_live_proxy ? {
			client = Client{ fetch: proxy_smoke_fetch }
		}
		// The organizer's official event page embeds this public video.
		video_id := 'so44788568'
		input := SearchQuery{ text: '今日が最高なんだもん', limit: 1 }
		mut params := snapshot_query(input)!
		params['filters[contentId][0]'] = video_id
		body := client.get(snapshot_host, snapshot_path, params)!
		result := parse_snapshot(body, input)!
		assert result.source == .snapshot
		assert result.total == 1 && result.videos.len == 1
		video := result.videos[0]
		assert video.id == video_id
		fields := video.snapshot_fields or { panic('Missing Snapshot field states') }
		tags_state := if tags := video.tags {
			if tags.len == 0 { 'empty' } else { 'present' }
		} else {
			'unavailable'
		}
		println('Snapshot HTTP 200 / API 200 / rows 1 / tags ${tags_state} / posted_at ${fields.posted_at} / thumbnail ${fields.thumbnail_url}')
	}
}
