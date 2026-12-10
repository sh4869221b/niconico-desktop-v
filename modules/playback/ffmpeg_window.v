module playback

import json2
import math
import strconv
import time

const ffmpeg_width = 640
const ffmpeg_height = 360
const ffmpeg_picture_size = ffmpeg_width * ffmpeg_height * 4
const ffmpeg_window_us = i64(500_000)
const ffmpeg_output_cap = 32 * 1024 * 1024
const ffmpeg_max_duration = i64(24 * 60 * 60 * 1_000_000)
const ffmpeg_max_preroll_us = i64(8_000_000)

pub struct FFmpegPacket {
pub:
	pts_us i64
	// Offsets designate payload only. Audio is stereo signed 16-bit LE at 48 kHz.
	offset int
	size   int
}

pub struct FFmpegWindow {
	data []u8
pub:
	generation  u64
	target_us   i64
	end_us      i64
	duration_us i64
	width       int = ffmpeg_width
	height      int = ffmpeg_height
	video       []FFmpegPacket
	audio       []FFmpegPacket
}

pub fn (window &FFmpegWindow) bytes(packet FFmpegPacket) ![]u8 {
	if packet.offset < 0 || packet.size < 0 || packet.offset > window.data.len
		|| packet.size > window.data.len - packet.offset {
		return error('FFmpeg の出力パケット範囲が無効です。')
	}
	return window.data[packet.offset..packet.offset + packet.size]
}

struct FFmpegInputInfo {
	format  FFmpegFormat
	streams []FFmpegSourceStream
	packets []FFmpegSourcePacket
}

struct FFmpegFormat {
	duration string
}

struct FFmpegPacketIndex {
	packets []FFmpegRawPacket
	streams []FFmpegRawStream
}

struct FFmpegRawStream {
	index      int
	codec_name string
	time_base  string
}

struct FFmpegRawPacket {
	stream_index int
	pts          i64
	pos          string
	size         string
}

fn ffmpeg_source_args() []string {
	return ['-protocol_whitelist', 'http,tcp', '-rw_timeout', '3000000', '-probesize', '2000000',
		'-analyzeduration', '2000000', '-f', 'hls']
}

fn ffmpeg_seconds(us i64) string {
	return '${f64(us) / 1_000_000:.6f}'
}

fn ffmpeg_source_us(value string, allow_negative bool) !i64 {
	seconds := strconv.atof64(value)!
	if !math.is_finite(seconds) || (!allow_negative && seconds <= 0)
		|| math.abs(seconds) > f64(ffmpeg_max_duration) / 1_000_000 {
		return error('FFmpeg の入力時刻が範囲外です。')
	}
	return i64(math.round(seconds * 1_000_000))
}

fn read_ffmpeg_window(job &FFmpegJob, tools FFmpegTools, url string, generation u64,
	target_us i64) !FFmpegWindow {
	input := ffmpeg_source_args()
	meta := run_ffmpeg_child(job, tools.ffprobe, ['-v', 'error', ...input, '-show_entries',
		'format=duration', '-of', 'json', url], 64 * 1024,
		10 * time.second) or { return error('FFmpeg HLS 初期化: ' + err.msg()) }
	reported := json2.decode[FFmpegInputInfo](meta)!
	if ffmpeg_source_us(reported.format.duration, false)! > ffmpeg_max_preroll_us {
		return error('FFmpeg の試験再生は8秒以内の検証用 VOD に限られます。')
	}
	packet_metadata := run_ffmpeg_child(job, tools.ffprobe, ['-v', 'error', ...input, '-read_intervals',
		'%+9', '-show_packets', '-show_entries',
		'packet=stream_index,pts_time,duration_time:stream=index,codec_type', '-of', 'json', url], 192 * 1024, 10 * time.second) or {
		return error('FFmpeg HLS 時刻確認: ' + err.msg())
	}
	origin, duration := ffmpeg_input_span(json2.decode[FFmpegInputInfo](packet_metadata)!)!
	if target_us < 0 || target_us >= duration {
		return error('FFmpeg のシーク位置が範囲外です。')
	}
	end := if duration < target_us + ffmpeg_window_us {
		duration
	} else {
		target_us + ffmpeg_window_us
	}
	if end > ffmpeg_max_preroll_us {
		return error('FFmpeg の試験シークは先頭8秒の範囲に限られます。')
	}
	begin_s := ffmpeg_seconds(origin + target_us)
	end_s := ffmpeg_seconds(origin + end)
	encoded := run_ffmpeg_child(job, tools.ffmpeg, ['-nostdin', '-hide_banner', '-v', 'error',
		'-xerror', '-copyts', ...input, '-threads', '2', '-i', url, '-map', '0:v:0', '-map', '0:a:0',
		'-to', end_s, '-vf',
		'trim=start=${begin_s}:end=${end_s},scale=640:360:force_original_aspect_ratio=decrease,pad=640:360:(ow-iw)/2:(oh-ih)/2,setsar=1',
		'-af', 'aresample=48000,atrim=start=${begin_s}:end=${end_s}', '-filter_threads', '1', '-c:v',
		'rawvideo', '-pix_fmt', 'rgba', '-threads:v', '1', '-fps_mode', 'passthrough',
		'-enc_time_base:v', 'filter', '-c:a', 'pcm_s16le', '-ac', '2', '-avoid_negative_ts', 'disabled',
		'-map_metadata', '-1', '-map_chapters', '-1', '-f', 'nut', 'pipe:1'], ffmpeg_output_cap, 15 * time.second) or { return error('FFmpeg 復号: ' + err.msg()) }
	data := encoded.bytes()
	index := probe_ffmpeg_output(job, tools.ffprobe, data) or { return error('FFmpeg 出力索引: ' + err.msg()) }
	return index_ffmpeg_window(data, json2.decode[FFmpegPacketIndex](index)!, generation, origin,
		target_us, end, duration)
}

struct FFmpegSourceStream {
	index      int
	codec_type string
}

struct FFmpegSourcePacket {
	stream_index  int
	pts_time      string
	duration_time string
}

// A master can report the audio rendition's start_time while video already
// has displayable pictures. Normalize both lanes from the same packet origin.
fn ffmpeg_input_span(source FFmpegInputInfo) !(i64, i64) {
	if source.streams.len != 2
		|| source.streams[0].codec_type !in ['video', 'audio']
		|| source.streams[1].codec_type !in ['video', 'audio']
		|| source.streams[0].codec_type == source.streams[1].codec_type
		|| source.streams[0].index == source.streams[1].index
		|| source.packets.len > 1536 {
		return error('FFmpeg は映像1系統・音声1系統の HLS に対応します。')
	}
	mut origin := ffmpeg_max_duration
	mut end := -ffmpeg_max_duration
	mut found := map[int]bool{}
	for packet in source.packets {
		if packet.stream_index !in [source.streams[0].index, source.streams[1].index] {
			return error('FFmpeg の入力ストリーム番号が無効です。')
		}
		pts := ffmpeg_source_us(packet.pts_time, true)!
		duration := ffmpeg_source_us(packet.duration_time, false)!
		if pts < origin { origin = pts }
		if pts + duration > end { end = pts + duration }
		if end - origin > ffmpeg_max_preroll_us {
			return error('FFmpeg の試験再生は8秒以内の検証用 VOD に限られます。')
		}
		found[packet.stream_index] = true
	}
	if end <= origin || found.len != 2 { return error('FFmpeg 入力が不完全です。') }
	return origin, end - origin
}

fn ffmpeg_scale(stream FFmpegRawStream) !i64 {
	num, den := stream.time_base.split_once('/') or { return error('FFmpeg の出力時刻が無効です。') }
	scale := strconv.parse_int(den, 10, 64)!
	if num != '1' || scale < 1 || scale > 1_000_000_000 {
		return error('FFmpeg の出力時刻が無効です。')
	}
	return scale
}

fn index_ffmpeg_window(data []u8, index FFmpegPacketIndex, generation u64, origin i64,
	target i64, end i64, duration i64) !FFmpegWindow {
	if index.streams.len != 2 || index.streams[0].index != 0 || index.streams[1].index != 1
		|| index.streams[0].codec_name != 'rawvideo' || index.streams[1].codec_name != 'pcm_s16le'
		|| index.packets.len > 512 {
		return error('FFmpeg の出力形式が無効です。')
	}
	scales := [ffmpeg_scale(index.streams[0])!, ffmpeg_scale(index.streams[1])!]
	mut video := []FFmpegPacket{}
	mut audio := []FFmpegPacket{}
	mut after := i64(0)
	for raw in index.packets {
		lane := raw.stream_index
		offset := strconv.parse_int(raw.pos, 10, 64)!
		size := strconv.parse_int(raw.size, 10, 64)!
		if lane !in [0, 1] || offset < after || size <= 0 || offset > data.len
			|| size > data.len - offset || raw.pts < -ffmpeg_max_duration * 1_000
			|| raw.pts > ffmpeg_max_duration * 1_000 {
			return error('FFmpeg の出力パケットが無効です。')
		}
		// Avoid overflowing raw ticks times a million.
		scale := scales[lane]
		pts := (raw.pts / scale) * 1_000_000 + (raw.pts % scale) * 1_000_000 / scale - origin
		if pts < target - 22 || pts >= end + 22 {
			return error('FFmpeg の出力時刻が要求範囲外です。')
		}
		packet := FFmpegPacket{ pts_us: pts, offset: int(offset), size: int(size) }
		if lane == 0 {
			if size != ffmpeg_picture_size || video.len != 0 && pts <= video.last().pts_us {
				return error('FFmpeg の映像出力が無効です。')
			}
			video << packet
		} else {
			if size % 4 != 0 || audio.len != 0 && pts <= audio.last().pts_us {
				return error('FFmpeg の音声出力が無効です。')
			}
			audio << packet
		}
		after = offset + size
	}
	if video.len == 0 && audio.len == 0 {
		return error('FFmpeg の要求区間に出力がありません。')
	}
	return FFmpegWindow{
		data:        data
		generation:  generation
		target_us:   target
		end_us:      end
		duration_us: duration
		video:       video
		audio:       audio
	}
}
