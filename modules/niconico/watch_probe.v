module niconico

import net.http
import net.urllib

// Present only in the explicitly instrumented app. It preserves the production
// request builder and relay while replacing both upstreams with one test server.
pub fn watch_probe_clients(port int) !(Client, WatchClient) {
	$if watch_ui_probe ? {
		if port < 1 || port > 65_535 {
			return error('invalid fixture port')
		}
		fetch := fn [port] (config http.FetchConfig) !http.Response {
			upstream := urllib.parse(config.url)!
			mut local := config
			local.url = 'http://127.0.0.1:${port}/fixture/${upstream.host}${upstream.path}'
			if upstream.raw_query != '' {
				local.url += '?' + upstream.raw_query
			}
			return fetch_bounded(local, int(local.stop_receiving_limit) - header_limit)
		}
		return Client{fetch: fetch}, WatchClient{fetch: fetch}
	} $else {
		return error('watch probe is not enabled')
	}
}
