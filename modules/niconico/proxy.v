module niconico

import io
import net.http
import net.ssl
import net.urllib

// The V 0.5.2 net.http proxy path does not propagate TLS validation.
// Dial the anonymous CONNECT tunnel, then verify TLS for the original host.
fn fetch_via_verified_proxy(config http.FetchConfig, proxy_url string, ca_file string) !http.Response {
	target := urllib.parse(config.url)!
	host := target.hostname()
	mut tcp := http.dial_tcp_via_proxy(proxy_url, '${host}:443')!
	defer {
		tcp.close() or {}
	}
	tcp.set_read_timeout(config.read_timeout)
	tcp.set_write_timeout(config.write_timeout)
	mut tls := ssl.new_ssl_conn(validate: true, verify: ca_file)!
	defer {
		tls.shutdown() or {}
	}
	tls.set_read_timeout(config.read_timeout)
	tls.connect(mut tcp, host)!

	headers := config.header.render(version: .v1_1)
	request := 'GET ${target.request_uri()} HTTP/1.1\r\nHost: ${host}\r\nConnection: close\r\nUser-Agent: ${app_name}\r\n'
	tls.write_string(request + headers + '\r\n')!

	mut body := []u8{}
	mut chunk := []u8{len: 8192}
	for {
		read := tls.read(mut chunk) or {
			if err is io.Eof {
				break
			}
			return err
		}
		if read == 0 {
			break
		}
		if body.len + read > response_limit + header_limit {
			return ServiceError{
				kind: .invalid_response
			}
		}
		body << chunk[..read]
	}
	mut guard := ResponseHeader{}
	guard.inspect(body, u64(body.len))!
	if !guard.complete {
		return ServiceError{
			kind: .invalid_response
		}
	}
	response := http.parse_response(body.bytestr()) or {
		return ServiceError{
			kind: .invalid_response
		}
	}
	if response.header.get(.transfer_encoding) or { '' } == '' {
		if length := response.header.get(.content_length) {
			if length != response.body.len.str() {
				return ServiceError{
					kind: .invalid_response
				}
			}
		}
	}
	return response
}
