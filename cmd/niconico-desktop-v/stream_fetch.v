module main

import net
import time

const stream_header_cap = 8 * 1024
const stream_playlist_cap = 8 * 1024
const stream_init_cap = 64 * 1024
const stream_fragment_cap = 256 * 1024
const stream_read_slice = 100 * time.millisecond
const stream_http_timeout = 3 * time.second

fn stream_decimal(value string, limit int) !int {
	if value.len == 0 || value.len > 9 {
		return error('invalid decimal field')
	}
	mut result := 0
	for digit in value {
		if digit < `0` || digit > `9` {
			return error('invalid decimal field')
		}
		result = result * 10 + int(digit - `0`)
		if result > limit {
			return error('decimal field exceeds limit')
		}
	}
	return result
}

fn stream_content_length(header string, limit int) !int {
	lines := header.split('\r\n')
	if !lines[0].starts_with('HTTP/1.1 200 ') && !lines[0].starts_with('HTTP/1.0 200 ') {
		return error('loopback server returned a non-200 response')
	}
	mut length := 0
	for line in lines[1..] {
		name, value := line.split_once(':') or { return error('invalid loopback response header') }
		match name.to_lower() {
			'content-length' {
				if length != 0 { return error('duplicate Content-Length') }
				length = stream_decimal(value.trim_space(), limit)!
				if length == 0 { return error('empty loopback response') }
			}
			'transfer-encoding', 'content-encoding' {
				return error('unsupported loopback response encoding')
			}
			else {}
		}
	}
	if length == 0 { return error('missing Content-Length') }
	return length
}

fn stream_read(mut conn net.TcpConn, buf &u8, length int, deadline u64, epoch &StreamEpoch,
	generation u64) !int {
	for {
		epoch.check(generation)!
		now := time.sys_mono_now()
		if now >= deadline { return error('loopback response timed out') }
		remaining := time.Duration(deadline - now)
		conn.set_read_timeout(if remaining < stream_read_slice {
			remaining
		} else {
			stream_read_slice
		})
		return conn.read_ptr(buf, length) or {
			if err.code() == net.err_timed_out_code { continue
			 }
			return error('loopback response ended early: ${err.msg()}')
		}
	}
	return error('loopback response timed out')
}

fn stream_get(port int, path string, limit int, epoch &StreamEpoch, generation u64) ![]u8 {
	epoch.check(generation)!
	deadline := time.sys_mono_now() + u64(stream_http_timeout)
	mut conn := net.dial_tcp('127.0.0.1:${port}')!
	defer { conn.close() or {} }
	conn.set_write_timeout(stream_read_slice)
	conn.write_string('GET /${path} HTTP/1.0\r\nHost: 127.0.0.1:${port}\r\nConnection: close\r\n\r\n')!
	mut header := []u8{cap: stream_header_cap}
	buf := []u8{len: 4096}
	mut body := []u8{}
	mut length := 0
	for length == 0 {
		remaining := min_int(buf.len, stream_header_cap - header.len)
		if remaining == 0 { return error('loopback response headers exceed limit') }
		read := stream_read(mut conn, buf.data, remaining, deadline, epoch, generation)!
		header << buf[..read]
		end := header.bytestr().index('\r\n\r\n') or { continue }
		length = stream_content_length(header[..end].bytestr(), limit)!
		if header.len - end - 4 > length { return error('oversized loopback response body') }
		body = []u8{cap: length}
		body << header[end + 4..]
	}
	for body.len < length {
		remaining := min_int(buf.len, length - body.len)
		read := stream_read(mut conn, buf.data, remaining, deadline, epoch, generation)!
		body << buf[..read]
	}
	epoch.check(generation)!
	return body
}

struct StreamResult {
	generation u64
	index      ?StreamIndex
	segment    ?StreamSegment
	failure    string
}

fn load_stream_index(port int, epoch &StreamEpoch, generation u64) !StreamIndex {
	manifest := stream_get(port, 'clip.m3u8', stream_playlist_cap, epoch, generation)!
	bytes := stream_get(port, 'init.mp4', stream_init_cap, epoch, generation)!
	init := stream_init(bytes)!
	layout := stream_layout(init.tracks[0].timescale)!
	return StreamIndex{
		count:  stream_segment_count(manifest.bytestr(), layout)!
		init:   init
		layout: layout
	}
}

fn load_stream_segment(port int, number int, index StreamIndex, epoch &StreamEpoch,
	generation u64) !StreamSegment {
	fetch_start := stream_perf_now()
	data := stream_get(port, 'seg${number}.m4s', stream_fragment_cap, epoch, generation)!
	$if stream_perf ? {
		println('stream perf-fetch ${generation} ${number} ${fetch_start} ${stream_perf_now()}')
	}
	return decode_stream_segment(index.init, data, number, epoch, generation)
}

fn stream_worker(port int, number int, index StreamIndex, epoch &StreamEpoch, generation u64,
	ready chan StreamResult) {
	if number < 0 {
		index_ready := load_stream_index(port, epoch, generation) or {
			ready <- StreamResult{
				generation: generation
				failure:    err.msg()
			}
			return
		}
		ready <- StreamResult{
			generation: generation
			index:      index_ready
		}
		return
	}
	segment := load_stream_segment(port, number, index, epoch, generation) or {
		ready <- StreamResult{
			generation: generation
			failure:    err.msg()
		}
		return
	}
	ready <- StreamResult{
		generation: generation
		segment:    segment
	}
}
