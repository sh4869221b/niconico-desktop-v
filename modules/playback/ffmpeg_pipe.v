module playback

import time

// Only the fixed Matroska mux produced by ffmpeg_stream_args is consumed here.
// Pipe read boundaries are unrelated to EBML elements.
struct FFmpegPipe {
mut:
	data []u8
	at int
	segment bool
	cluster bool
	clock i64 = -1
	video i64 = -1
	audio i64 = -1
}

struct FFmpegSample {
	lane int
	ms i64
	data []u8
}

struct FFmpegStreamEvent {
	sample FFmpegSample
	duration_ms i64
	finished bool
	failure string
}

fn ffmpeg_element(buffer []u8, raw bool) (u64, int, bool) {
	if buffer.len == 0 || buffer[0] == 0 { return 0, 0, false }
	mut mask := u8(0x80)
	mut width := 1
	for buffer[0] & mask == 0 {
		mask >>= 1
		width++
	}
	if buffer.len < width { return 0, 0, false }
	mut value := u64(if raw { buffer[0] } else { buffer[0] & (mask - 1) })
	for byte in buffer[1..width] { value = (value << 8) | byte }
	return value, width, !raw && value == (u64(1) << (width * 7)) - 1
}

fn (mut pipe FFmpegPipe) append(chunk []u8) ! {
	if pipe.at != 0 {
		pipe.data.delete_many(0, pipe.at)
		pipe.at = 0
	}
	if chunk.len > 2 * ffmpeg_picture_size - pipe.data.len {
		return error('FFmpeg のパイプが上限を超えました。')
	}
	pipe.data << chunk
}

fn (mut pipe FFmpegPipe) take() !FFmpegSample {
	for pipe.at < pipe.data.len {
		left := unsafe { pipe.data[pipe.at..] }
		if left[0] == 0 { return error('FFmpeg のパイプ要素が無効です。') }
		id, id_len, _ := ffmpeg_element(left, true)
		if id_len == 0 || left.len <= id_len { break }
		if id_len > 4 || left[id_len] == 0 { return error('FFmpeg のパイプ要素が無効です。') }
		size, size_len, unknown := ffmpeg_element(left[id_len..], false)
		if size_len == 0 { break }
		header := id_len + size_len
		match id {
			0x18538067 {
				if pipe.segment || !unknown { return error('FFmpeg のセグメントが無効です。') }
				pipe.segment = true
				pipe.at += header
				continue
			}
			0x1f43b675 {
				if !pipe.segment { return error('FFmpeg のクラスタが無効です。') }
				pipe.cluster = true
				pipe.clock = -1
				pipe.at += header
				continue
			}
			else {}
		}
		if unknown || size > ffmpeg_picture_size + 4 {
			return error('FFmpeg のパイプ要素が上限を超えました。')
		}
		if size > u64(left.len - header) { break }
		body := left[header..header + int(size)]
		pipe.at += header + int(size)
		match id {
			0xe7 {
				if !pipe.cluster || body.len !in 1 .. 6 || pipe.clock >= 0 {
					return error('FFmpeg のクラスタ時刻が無効です。')
				}
				pipe.clock = 0
				for byte in body { pipe.clock = (pipe.clock << 8) | byte }
			}
			0xa3 {
				if !pipe.cluster || pipe.clock < 0 || body.len <= 4
					|| body[0] !in [u8(0x81), 0x82] || body[3] & 0x06 != 0 {
					return error('FFmpeg の出力パケットが無効です。')
				}
				ms := pipe.clock + i64(i16((u16(body[1]) << 8) | body[2]))
				if ms < 0 || ms > ffmpeg_max_duration / 1000 {
					return error('FFmpeg の出力時刻が範囲外です。')
				}
				payload := body[4..]
				lane := int(body[0] & 0x7f)
				if lane == 1 {
					if payload.len != ffmpeg_picture_size || ms <= pipe.video {
						return error('FFmpeg の映像パケットが無効です。')
					}
					pipe.video = ms
				} else {
					if payload.len > 16384 || payload.len % 4 != 0 || ms <= pipe.audio {
						return error('FFmpeg の音声パケットが無効です。')
					}
					pipe.audio = ms
				}
				return FFmpegSample{lane: lane, ms: ms, data: payload.clone()}
			}
			0x1a45dfa3, 0x114d9b74, 0x1549a966, 0x1654ae6b, 0x1254c367, 0xec {}
			else { return error('FFmpeg のパイプ要素に対応していません。') }
		}
	}
	return FFmpegSample{}
}

fn ffmpeg_emit(job &FFmpegJob, out chan FFmpegStreamEvent, event FFmpegStreamEvent) ! {
	for {
		job.check()!
		select {
			out <- event { return }
			5 * time.millisecond {}
		}
	}
}
