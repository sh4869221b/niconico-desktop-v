module playback

import crypto.rand
import net
import time

// FFprobe indexes the exact in-memory mux output. The private, one-use
// loopback route avoids files containing decoded audio or video on disk.
fn probe_ffmpeg_output(job &FFmpegJob, executable string, data []u8) !string {
	path := '/' + rand.bytes(24)!.hex()
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	address := (listener.addr() or {
		listener.close() or {}
		return error('FFmpeg の出力索引を初期化できません。')
	}).str()
	listener.set_accept_timeout(100 * time.millisecond)
	mut cancel := &FFmpegJob{}
	server := spawn serve_ffmpeg_output(mut listener, address, path, data, cancel)
	defer {
		cancel.cancel()
		server.wait()
	}
	return run_ffmpeg_child(job, executable, ['-v', 'error', '-protocol_whitelist', 'http,tcp',
		'-rw_timeout', '3000000', '-seekable', '0', '-f', 'nut', '-show_packets', '-show_entries',
		'stream=index,codec_name,time_base:packet=stream_index,pts,pos,size', '-of', 'json',
		'http://' + address + path], 128 * 1024, 5 * time.second)
}

fn serve_ffmpeg_output(mut listener net.TcpListener, address string, path string, data []u8,
	cancel &FFmpegJob) {
	defer { listener.close() or {} }
	for {
		cancel.check() or { return }
		mut socket := listener.accept() or { continue }
		if write_ffmpeg_index(mut socket, address, path, data) {
			return
		}
	}
}

fn write_ffmpeg_index(mut socket net.TcpConn, address string, path string, data []u8) bool {
	defer { socket.close() or {} }
	socket.set_read_deadline(time.now().add(1 * time.second))
	socket.set_write_timeout(2 * time.second)
	if socket.read_line_max(256) != 'GET ${path} HTTP/1.1\r\n' { return false }
	mut host := ''
	mut total := 0
	for {
		line := socket.read_line_max(1024)
		total += line.len
		if line.len == 0 || line.len >= 1024 || total > 4096 { return false }
		if line == '\r\n' { break }
		if line.all_before(':').to_lower() == 'host' {
			if host != '' { return false }
			host = line.all_after(':').trim_space()
		}
	}
	if host != address { return false }
	socket.write_string('HTTP/1.1 200 OK\r\nContent-Length: ${data.len}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n') or {
		return true
	}
	socket.write(data) or {}
	return true
}
