// One anonymous attempt through the stock watch client and first-party grant.
module main

import net.http
import niconico
import time

fn main() {
	client := niconico.new_watch_client()
	source := client.authorize('sm9', '', .economy) or {
		if err is niconico.WatchError {
			println('Guest sm9 authorization: ${err.reason}; HTTP status ${err.status}')
			if err.reason == .transport {
				exit(3)
			}
		} else {
			println('Guest sm9 authorization: unclassified error')
		}
		return
	}
	mut relay := client.relay(source) or {
		println('Guest sm9 authorization granted; local relay failed')
		return
	}
	defer { relay.stop() }
	reply := http.fetch(
		url: relay.url
		allow_redirect: false
		max_retries: 1
		read_timeout: 12 * time.second
		stop_receiving_limit: 2_100_000
	) or {
		println('Guest sm9 authorization granted; master playlist unavailable')
		return
	}
	println('Guest sm9 authorization granted; master status ${reply.status_code}; HLS marker ${reply.body.starts_with("#EXTM3U")}')
}
