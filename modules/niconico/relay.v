module niconico

import crypto.rand
import net
import net.http
import net.urllib
import sync
import sync.stdatomic
import time

const max_playlist = 2 * 1024 * 1024
const max_fragment = 32 * 1024 * 1024
const max_relay_routes = 18_000

@[heap]
pub struct StreamRelay {
	address string
	prefix string
	client WatchClient
	source AuthorizedStream
	mutex &sync.Mutex
	slots chan bool
	ffmpeg bool
mut:
	closed u64
	failure_code u64
	paths map[string]string
	targets map[string]string
pub:
	url string
}

// The decoder sees only short-lived loopback routes. Upstream URLs and grants
// remain private to this relay and are never embedded in URLs or headers it sends.
pub fn (c WatchClient) relay(source AuthorizedStream) !&StreamRelay {
	return c.open_relay(source, false)
}

// The same bounded broker, with the playlist grammar narrowed for the CLI.
pub fn (c WatchClient) ffmpeg_relay(source AuthorizedStream) !&StreamRelay {
	return c.open_relay(source, true)
}

pub fn (relay &StreamRelay) ffmpeg_input() !string {
	if !relay.ffmpeg || !relay.alive() {
		return error('FFmpeg 用のローカル配信中継を確認できません。')
	}
	return relay.url
}

fn (c WatchClient) open_relay(source AuthorizedStream, ffmpeg bool) !&StreamRelay {
	permitted_delivery(source.playlist)!
	prefix := rand.bytes(24)!.hex()
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	address := (listener.addr() or {
		listener.close() or {}
		return err
	}).str()
	listener.set_accept_timeout(250 * time.millisecond)
	path := '/${prefix}/0.m3u8'
	relay := &StreamRelay{
		address: address
		ffmpeg: ffmpeg
		prefix: '/${prefix}/'
		client: c
		source: source
		mutex: sync.new_mutex()
		slots: chan bool{cap: 6}
		paths: {source.playlist: path}
		targets: {path: source.playlist}
		url: 'http://' + address + path
	}
	spawn relay.serve(mut listener)
	return relay
}

pub fn (mut relay StreamRelay) stop() {
	stdatomic.store_u64(&relay.closed, 1)
}

pub fn (relay &StreamRelay) alive() bool {
	return stdatomic.load_u64(&relay.closed) == 0
}

pub fn (relay &StreamRelay) failure() AccountFailure {
	return match stdatomic.load_u64(&relay.failure_code) {
		403, 410 { .stream_url_expired }
		502 { .server }
		else { .none }
	}
}

fn (relay &StreamRelay) serve(mut listener net.TcpListener) {
	defer { listener.close() or {} }
	for relay.alive() {
		mut socket := listener.accept() or { continue }
		select {
			relay.slots <- true {
				spawn relay.handle(mut socket)
			}
			else {
				socket.close() or {}
			}
		}
	}
}

fn (relay &StreamRelay) handle(mut socket net.TcpConn) {
	defer {
		_ := <-relay.slots
		socket.close() or {}
	}
	socket.set_read_deadline(time.now().add(3 * time.second))
	socket.set_write_timeout(5 * time.second)
	request := relay.read_request(mut socket) or {
		send_relay_response(mut socket, 404, '', '', '', '', false) or {}
		return
	}
	out := relay.fetch_segment(request) or {
		status := if err.code() in [403, 410] { err.code() } else { 502 }
		stdatomic.store_u64(&relay.failure_code, u64(status))
		if relay.alive() {
			send_relay_response(mut socket, status, '', '', '', '', false) or {}
		}
		return
	}
	if relay.alive() {
		send_relay_response(mut socket, out.status, out.mime, out.content_range, out.content_length, out.body,
			request.method == .head) or {}
	}
}

struct RelayRequest {
	method http.Method
	target string
	range_header string
}

fn valid_range(value string) bool {
	if !value.starts_with('bytes=') || value.len > 48 {
		return false
	}
	parts := value[6..].split('-')
	if parts.len != 2 || parts[0].len == 0 && parts[1].len == 0 {
		return false
	}
	return parts.all(it.bytes().all(it >= `0` && it <= `9`))
}

fn (relay &StreamRelay) read_request(mut socket net.TcpConn) !RelayRequest {
	parts := socket.read_line_max(1024).trim_space().split(' ')
	if parts.len != 3 || parts[0] !in ['GET', 'HEAD'] || parts[2] !in ['HTTP/1.0', 'HTTP/1.1']
		|| !parts[1].starts_with(relay.prefix) {
		return error('invalid media request')
	}
	relay.mutex.lock()
	target := relay.targets[parts[1]]
	relay.mutex.unlock()
	if target == '' {
		return error('unknown media route')
	}
	mut host := ''
	mut range_header := ''
	mut size := 0
	for {
		line := socket.read_line_max(2048)
		size += line.len
		if line.len == 0 || line.len >= 2048 || size > 8192 {
			return error('invalid media header')
		}
		if line == '\r\n' {
			break
		}
		key := line.all_before(':').to_lower()
		value := line.all_after(':').trim_space()
		match key {
			'host' {
				if host != '' {
					return error('duplicate media host')
				}
				host = value
			}
			'range' {
				if range_header != '' || !valid_range(value) {
					return error('invalid media byte range')
				}
				range_header = value
			}
			else {}
		}
	}
	if host != relay.address {
		return error('unknown media host')
	}
	return RelayRequest{
		method: if parts[0] == 'HEAD' { .head } else { .get }
		target: target
		range_header: range_header
	}
}

struct RelayedResource {
	status int
	mime string
	content_range string
	content_length string
	body string
}

fn (relay &StreamRelay) fetch_segment(request RelayRequest) !RelayedResource {
	base := permitted_delivery(request.target)!
	is_playlist := request.target == relay.source.playlist || base.path.ends_with('.m3u8')
	mut header := http.Header{}
	header.add(.accept_encoding, 'identity')
	header.add(.referer, watch_origin + '/')
	header.add_custom('Origin', watch_origin)!
	if base.host == delivery_host && relay.source.delivery_cookie != ''
		&& cookie_path_matches(relay.source.delivery_path, base.path) {
		if relay.source.delivery_expires > 0 && relay.source.delivery_expires <= time.now().unix() {
			return error_with_code('media grant expired', 410)
		}
		header.add(.cookie, 'domand_bid=' + relay.source.delivery_cookie)
	}
	if !is_playlist && request.range_header != '' {
		header.add_custom('Range', request.range_header)!
	}
	method := if is_playlist { http.Method.get } else { request.method }
	out := relay.client.fetch(watch_request(method, request.target, header, '',
		if is_playlist { max_playlist } else { max_fragment }))!
	if out.status_code !in [200, 206] {
		return error_with_code('media delivery rejected', out.status_code)
	}
	if is_playlist {
		mut relay_ptr := unsafe { &StreamRelay(relay) }
		return RelayedResource{
			status: 200
			mime: 'application/vnd.apple.mpegurl'
			body: if relay.ffmpeg { relay_ptr.rewrite_ffmpeg_playlist(out.body, base)! } else { relay_ptr.rewrite_playlist(out.body, base)! }
		}
	}
	mime := if is_playlist { 'application/vnd.apple.mpegurl' } else { media_type(base.path) }
	content_range := out.header.get(.content_range) or { '' }
	if content_range.len > 80 || content_range.contains_any('\r\n')
		|| (out.status_code == 206 && content_range == '') {
		return error('invalid media byte range response')
	}

	length := out.header.get(.content_length) or { '' }
	if length.len > 12 || !length.bytes().all(it >= `0` && it <= `9`) {
		return error('invalid media response length')
	}
	return RelayedResource{
		status: out.status_code
		mime: mime
		content_range: content_range
		content_length: length
		body: out.body
	}
}

fn media_type(path string) string {
	return if path.ends_with('.ts') {
		'video/mp2t'
	} else if path.ends_with('.cmfa') || path.ends_with('.aac') {
		'audio/mp4'
	} else if path.ends_with('.cmfv') || path.ends_with('.mp4') || path.ends_with('.m4s') {
		'video/mp4'
	} else {
		'application/octet-stream'
	}
}

fn send_relay_response(mut socket net.TcpConn, status int, mime string, range_header string, content_length string, body string, head bool) ! {
	size := if head && content_length != '' { content_length } else { body.len.str() }
	mut header := 'HTTP/1.1 ${status} ${if status == 200 { 'OK' } else if status == 206 { 'Partial Content' } else { 'Media unavailable' }}\r\nConnection: close\r\nCache-Control: no-store\r\nContent-Length: ${size}\r\n'
	if mime != '' {
		header += 'Content-Type: ${mime}\r\n'
	}
	if range_header != '' {
		header += 'Content-Range: ${range_header}\r\n'
	}
	socket.write_string(header + '\r\n')!
	if !head && body.len != 0 {
		socket.write_string(body)!
	}
}

fn (mut relay StreamRelay) assign(base urllib.URL, reference string) !string {
	target := base.parse(reference)!.str()
	url := permitted_delivery(target)!
	suffix := url.path.all_after_last('.')
	if suffix !in ['m3u8', 'mp4', 'm4s', 'ts', 'aac', 'cmfa', 'cmfv', 'key'] {
		return error('unsupported media resource type')
	}
	relay.mutex.lock()
	defer { relay.mutex.unlock() }
	if path := relay.paths[target] {
		return 'http://' + relay.address + path
	}
	if relay.paths.len >= max_relay_routes {
		return error('too many HLS resources')
	}
	path := relay.prefix + relay.paths.len.str() + '.' + suffix
	relay.paths[target] = path
	relay.targets[path] = target
	return 'http://' + relay.address + path
}

fn (mut relay StreamRelay) rewrite_playlist(text string, base urllib.URL) !string {
	if text.len > max_playlist || !text.starts_with('#EXTM3U\n') && !text.starts_with('#EXTM3U\r\n') {
		return error('invalid HLS playlist')
	}
	mut result := []string{}
	for row in text.split_into_lines() {
		line := row.trim_space()
		if line.len > 12_000 || line.starts_with('#EXT-X-DEFINE:')
			|| line.starts_with('#EXT-X-CONTENT-STEERING:') || line.starts_with('#EXT-X-SESSION-KEY:') {
			return error('unsupported HLS indirection')
		}
		if line.starts_with('#EXT-X-KEY:') && !(line == '#EXT-X-KEY:METHOD=NONE'
			|| line.starts_with('#EXT-X-KEY:METHOD=AES-128,') && !line.contains('KEYFORMAT')) {
			return error('unsupported HLS protection')
		}
		if line != '' && !line.starts_with('#') {
			result << relay.assign(base, line)!
		} else if start := line.index('URI=') {
			if start + 5 >= line.len || line[start + 4] != `"` {
				return error('unsupported HLS resource attribute')
			}
			rest := line[start + 5..]
			end := rest.index('"') or { return error('invalid HLS resource attribute') }
			if rest[end + 1..].contains('URI=') {
				return error('unsupported HLS resource attributes')
			}
			result << line[..start + 5] + relay.assign(base, rest[..end])! + rest[end..]
		} else {
			result << line
		}
	}
	return result.join('\n') + '\n'
}
