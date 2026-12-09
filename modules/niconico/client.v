module niconico

import x.json2
import net
import net.http
import net.urllib
import time

const snapshot_host = 'snapshot.search.nicovideo.jp'
const legacy_host = 'ext.nicovideo.jp'
const catalog_host = 'nvapi.nicovideo.jp'
const response_limit = 2 * 1024 * 1024
const header_limit = 16 * 1024
const app_name = 'NiconicoDesktopV'

type PublicFetcher = fn (http.FetchConfig) !http.Response

// Client retrieves public metadata synchronously. Call from a worker in a GUI.
pub struct Client {
	fetch PublicFetcher = fetch_metadata
}

// new_client creates an anonymous public metadata client.
pub fn new_client() Client {
	return Client{}
}

// new_proxy_client uses an anonymous HTTP CONNECT proxy and an optional CA bundle.
pub fn new_proxy_client(proxy_url string, ca_file string) !Client {
	address := urllib.parse(proxy_url) or { return ServiceError{
		kind: .invalid_input
	} }
	if address.scheme != 'http' || address.host == '' || proxy_url.contains('@') {
		return ServiceError{
			kind: .invalid_input
		}
	}
	return Client{
		fetch: fn [proxy_url, ca_file] (config http.FetchConfig) !http.Response {
			return fetch_via_verified_proxy(config, proxy_url, ca_file)
		}
	}
}

@[heap]
struct ResponseHeader {
	limit int = response_limit
mut:
	prefix   string
	complete bool
}

// V 0.5.2 decodes Content-Encoding internally. Request identity and check the
// raw HTTP/1.1 header before net.http can decompress an unexpected response.
fn fetch_metadata(config http.FetchConfig) !http.Response {
	return fetch_bounded(config, response_limit)
}

fn fetch_bounded(config http.FetchConfig, limit int) !http.Response {
	mut request := config
	guard := &ResponseHeader{limit: limit}
	request.user_ptr = guard
	request.on_progress = check_response_header
	request.enable_http2 = false
	request.disable_connection_reuse = true
	response := http.fetch(request)!
	if !guard.complete {
		return ServiceError{
			kind: .invalid_response
		}
	}
	return response
}

fn check_response_header(req &http.Request, chunk []u8, received u64) ! {
	mut guard := unsafe { &ResponseHeader(req.user_ptr) }
	guard.inspect(chunk, received)!
}

fn (mut guard ResponseHeader) inspect(chunk []u8, received u64) ! {
	if received > u64(guard.limit + header_limit) {
		return ServiceError{
			kind: .invalid_response
		}
	}
	if guard.complete {
		return
	}
	remaining := header_limit - guard.prefix.len
	guard.prefix += chunk[..if chunk.len < remaining { chunk.len } else { remaining }].bytestr()
	end := guard.prefix.index('\r\n\r\n') or {
		if guard.prefix.len == header_limit {
			return ServiceError{
				kind: .invalid_response
			}
		}
		return
	}
	for line in guard.prefix[..end].split('\r\n') {
		if line.starts_with(' ') || line.starts_with('\t')
			|| (line.all_before(':').trim_space().to_lower() == 'content-encoding'
			&& line.all_after(':').trim_space().to_lower() != 'identity') {
			return ServiceError{
				kind: .invalid_response
			}
		}
	}
	guard.complete = true
	guard.prefix = ''
}

fn query_string(values map[string]string) string {
	mut fields := []string{cap: values.len}
	mut keys := values.keys()
	keys.sort()
	for key in keys {
		fields << urllib.query_escape(key) + '=' + urllib.query_escape(values[key])
	}
	return fields.join('&')
}

fn status_error(status int) ServiceError {
	kind := match status {
		401, 403 { ErrorKind.access_denied }
		404, 410, 451 { ErrorKind.unavailable }
		429 { ErrorKind.rate_limited }
		else { ErrorKind.service }
	}

	return ServiceError{
		kind:   kind
		status: status
	}
}

fn (c Client) get(host string, path string, query map[string]string) !string {
	mut header := http.Header{}
	header.add(.accept_encoding, 'identity')
	match host {
		catalog_host {
			header.add_custom('X-Frontend-Id', '6')!
			header.add_custom('X-Frontend-Version', '0')!
			header.add(.accept, 'application/json')
		}
		snapshot_host {
			header.add(.accept, 'application/json')
		}
		legacy_host {
			// The legacy endpoint negotiates a wildcard even though its body is XML.
			header.add(.accept, '*/*')
		}
		else {
			return ServiceError{
				kind: .invalid_input
			}
		}
	}

	suffix := if query.len == 0 { '' } else { '?' + query_string(query) }
	res := c.fetch(http.FetchConfig{
		method:               .get
		url:                  'https://${host}${path}${suffix}'
		header:               header
		user_agent:           app_name
		validate:             true
		allow_redirect:       false
		max_retries:          1
		read_timeout:         8 * time.second
		write_timeout:        8 * time.second
		stop_receiving_limit: response_limit + 1
	}) or {
		if err is ServiceError {
			return err
		}
		if err.code() in [net.err_connect_timed_out.code(), net.err_timed_out_code] {
			return ServiceError{
				kind: .timeout
			}
		}
		return ServiceError{
			kind: .transport
		}
	}
	if res.status_code != 200 {
		return status_error(res.status_code)
	}
	if res.body.len > response_limit {
		return ServiceError{
			kind: .invalid_response
		}
	}
	return res.body
}

struct Meta {
	status int
}

struct Envelope {
	meta Meta
	data string @[raw]
}

fn check_api_status(status int) ! {
	if status < 100 || status > 599 {
		return ServiceError{
			kind: .invalid_response
		}
	}
	if status != 200 {
		return status_error(status)
	}
}

fn decode_data[T](body string) !T {
	result := json2.decode[Envelope](body) or { return ServiceError{
		kind: .invalid_response
	} }
	check_api_status(result.meta.status)!
	// Raw data lets the server report an error with an arbitrary data type.
	if !result.data.starts_with('{') {
		return ServiceError{
			kind: .invalid_response
		}
	}
	return json2.decode[T](result.data) or { return ServiceError{
		kind: .invalid_response
	} }
}
