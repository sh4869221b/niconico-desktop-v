module niconico

import json2
import net.http
import net.urllib
import time

const snapshot_host = 'snapshot.search.nicovideo.jp'
const legacy_host = 'ext.nicovideo.jp'
const catalog_host = 'nvapi.nicovideo.jp'
const response_limit = 2 * 1024 * 1024
const app_name = 'NiconicoDesktopV'

type PublicFetcher = fn (http.FetchConfig) !http.Response

// Client retrieves public metadata synchronously. Call from a worker in a GUI.
pub struct Client {
	fetch PublicFetcher = http.fetch
}

// new_client creates an anonymous public metadata client.
pub fn new_client() Client {
	return Client{}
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
	return ServiceError{ kind: kind, status: status }
}

fn (c Client) get(host string, path string, query map[string]string) !string {
	mut header := http.Header{}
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
			return ServiceError{ kind: .invalid_input }
		}
	}
	suffix := if query.len == 0 { '' } else { '?' + query_string(query) }
	res := c.fetch(http.FetchConfig{
		method:                       .get
		url:                          'https://${host}${path}${suffix}'
		header:                       header
		user_agent:                   app_name
		validate:                     true
		allow_redirect:               false
		max_retries:                  1
		read_timeout:                 8 * time.second
		write_timeout:                8 * time.second
		stop_receiving_limit:         response_limit + 1
		max_total_decompressed_bytes: response_limit + 1
	}) or { return ServiceError{ kind: .transport } }
	if res.status_code != 200 {
		return status_error(res.status_code)
	}
	if res.body.len > response_limit {
		return ServiceError{ kind: .invalid_response }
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
		return ServiceError{ kind: .invalid_response }
	}
	if status != 200 {
		return status_error(status)
	}
}

fn decode_data[T](body string) !T {
	result := json2.decode[Envelope](body) or { return ServiceError{ kind: .invalid_response } }
	check_api_status(result.meta.status)!
	// Raw data lets the server report an error with an arbitrary data type.
	if !result.data.starts_with('{') {
		return ServiceError{ kind: .invalid_response }
	}
	return json2.decode[T](result.data) or { return ServiceError{ kind: .invalid_response } }
}
