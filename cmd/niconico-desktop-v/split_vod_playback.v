module main

import localvod
import media
import sync
import time

const split_vod_preroll = 9600
const split_vod_max_ticks = i64(u64(1) << 45)

struct SplitVodPicture {
	frame media.VideoFrame
	at    i64 // Absolute source position in 48 kHz frames.
	end   i64
}

@[heap]
struct SplitVodPlayback {
	port             int
	epoch            &StreamEpoch
	generation       u64
	seek_fixture     bool
	point            ?SplitSeekFixturePoint
	local_path       string
	x264_tail_compat bool
mut:
	frame_trace     &LocalVodFrameTrace = unsafe { nil }
	queue           &StreamAudioQueue
	lock            &sync.Mutex
	pictures        []SplitVodPicture
	leased          bool // The UI is uploading a picture outside the lock.
	origin          i64
	configured      bool
	fixture_proved  bool
	preroll_blocked bool
	finished        bool
	failure         string
	retry_id        u64
	retry_pressed   bool
}

struct SplitVodSnapshot {
	origin          i64
	configured      bool
	fixture_proved  bool
	preroll_blocked bool
	finished        bool
	failure         string
	retry_id        u64
}

fn (mut p SplitVodPlayback) snapshot() SplitVodSnapshot {
	p.lock.lock()
	defer { p.lock.unlock() }
	return SplitVodSnapshot{p.origin, p.configured, p.fixture_proved, p.preroll_blocked, p.finished, p.failure, p.retry_id}
}

fn (mut p SplitVodPlayback) take(position i64) ?SplitVodPicture {
	p.lock.lock()
	defer { p.lock.unlock() }
	$if vod_dxgi_trace ? {
		if p.frame_trace != unsafe { nil } {
			p.frame_trace.before_take(position)
		}
	}
	for p.pictures.len > 0 && p.pictures[0].at <= position {
		picture := p.pictures[0]
		for i in 1 .. p.pictures.len {
			p.pictures[i - 1] = p.pictures[i]
		}
		p.pictures[p.pictures.len - 1] = SplitVodPicture{}
		p.pictures.delete_last()
		$if vod_dxgi_trace ? {
			if p.frame_trace != unsafe { nil } {
				p.frame_trace.pop(local_vod_frame_id(picture.at, picture.end, p.origin), position >= picture.end)
			}
		}
		if position < picture.end {
			p.leased = true
			return picture
		}
		$if stream_trace ? {
			println('split skip ${picture.at} ${position}')
			if p.seek_fixture {
				println('splitseek skip ${p.generation} ${picture.at}')
			}
		}
	}
	return none
}

fn (mut p SplitVodPlayback) release() {
	p.lock.lock()
	p.leased = false
	p.lock.unlock()
}

fn (mut p SplitVodPlayback) occupancy() int {
	p.lock.lock()
	defer { p.lock.unlock() }
	return p.pictures.len + int(p.leased)
}

fn split_vod_resource(name string, ext string) !string {
	if name.len <= ext.len || name.len >= 64 || !name.ends_with(ext) {
		return error('分離VODのローカル素材名が無効です。')
	}
	for byte in name[..name.len - ext.len] {
		if !byte.is_alnum() && byte != `-` && byte != `_` {
			return error('分離VODは固定のループバック素材に限定されます。')
		}
	}
	return name
}

fn (mut p SplitVodPlayback) read_resource(name string, ext string, limit int, request_id u64) ![]u8 {
	path := split_vod_resource(name, ext)!
	data := stream_get(p.port, path, limit, p.epoch, p.generation) or {
		if !p.seek_fixture || request_id == 0 {
			return err
		}
		// No response was supplied to media. Retry this transport request
		// once with its original identity, without changing the cursor.
		p.wait_for_retry(request_id, path)!
		stream_get(p.port, path, limit, p.epoch, p.generation)!
	}
	if p.seek_fixture {
		verify_split_seek_fixture(path, data)!
	}
	return data
}

fn (mut p SplitVodPlayback) wait_for_retry(id u64, path string) ! {
	p.epoch.check(p.generation)!
	p.lock.lock()
	p.retry_id = id
	p.retry_pressed = false
	p.lock.unlock()
	defer {
		p.lock.lock()
		p.retry_id = 0
		p.retry_pressed = false
		p.lock.unlock()
	}
	$if stream_trace ? {
		println('splitseek retry-wait ${p.generation} ${id} ${path}')
	}
	for {
		p.epoch.check(p.generation)!
		p.lock.lock()
		pressed := p.retry_pressed
		p.lock.unlock()
		if pressed {
			break
		}
		time.sleep(10 * time.millisecond)
	}
	p.epoch.check(p.generation)!
	$if stream_trace ? {
		println('splitseek retry-resume ${p.generation} ${id} ${path}')
	}
}

fn (mut p SplitVodPlayback) request_retry() {
	p.lock.lock()
	if p.retry_id != 0 {
		p.retry_pressed = true
	}
	p.lock.unlock()
}

struct SplitVodInput {
	local ?&localvod.Source
}

fn (input SplitVodInput) read(mut p SplitVodPlayback, playlist string, name string, ext string, limit int, request_id u64) ![]u8 {
	if source := input.local {
		p.epoch.check(p.generation)!
		return source.read(localvod.resolve(playlist, name, ext)!, ext, limit)
	}
	return p.read_resource(name, ext, limit, request_id)
}

fn (input SplitVodInput) read_playlist(mut p SplitVodPlayback, uri string) !media.Playlist {
	data := input.read(mut p, '', uri, '.m3u8', stream_playlist_cap, 0)!.bytestr()
	if input.local != none {
		return media.parse_local_split_vod_playlist(data)
	}
	return media.parse_split_vod_playlist(data)
}

fn (input SplitVodInput) open_lane(mut p SplitVodPlayback, uri string, codec media.Codec) !media.SplitVodRendition {
	playlist := input.read_playlist(mut p, uri)!
	if playlist.segments.len > stream_max_segments {
		return error('分離VODの断片数が上限を超えています。')
	}
	if input.local != none {
		for segment in playlist.segments {
			localvod.resolve(uri, segment.uri, '.m4s')!
		}
	}
	map_uri := media.split_vod_init_uri(playlist)!
	init := input.read(mut p, uri, map_uri, '.mp4', stream_init_cap, 0)!
	return media.new_split_vod_rendition(playlist, init, codec)
}

fn split_vod_min(a i64, b i64) i64 {
	return if a < b { a } else { b }
}

fn split_vod_sample_clock(ticks i64, timescale u32) !i64 {
	if timescale == 0 || ticks < 0 || ticks > split_vod_max_ticks {
		return error('分離VODの時刻が範囲外です。')
	}
	numerator := ticks * stream_rate
	if numerator % i64(timescale) != 0 {
		return error('48 kHz単位に一致しない時刻には対応していません。')
	}
	return numerator / i64(timescale)
}

struct SplitVodMux {
	zero []i16 = []i16{len: stream_aac_frames * 2}
mut:
	ready          bool
	written        i64
	video_start    i64
	video_end      i64
	audio_start    i64
	audio_end      i64
	pending        []i16
	pending_at     i64
	max_pictures   int
	max_pcm        int
	first_seek_pcm int
}

// Publish only the portion of the audio lane which lies within the known
// video horizon. Before audio starts and after its true EOF, zeros on the
// common timeline are deliberate. The callback owns advancement of that clock.
fn (mut m SplitVodMux) flush(mut queue StreamAudioQueue, video_done bool, audio_done bool) ! {
	for {
		end := if video_done { m.audio_end } else { m.video_end }
		room := stream_audio_capacity - queue.queued_frames()
		if m.written >= end || room == 0 {
			break
		}
		mut source_pcm := false
		mut skip := 0
		mut available := stream_aac_frames
		if m.written < m.audio_start {
			available = int(split_vod_min(m.audio_start - m.written, stream_aac_frames))
		} else if m.pending.len > 0 {
			skip = int(m.written - m.pending_at)
			source_pcm = true
			available = m.pending.len / 2 - skip
		} else if !audio_done {
			break
		}
		count := min_int(available, min_int(room, int(split_vod_min(end - m.written,
			stream_aac_frames))))
		pcm := if source_pcm { m.pending } else { m.zero }
		if count <= 0 || !queue.enqueue(pcm[..2 * (skip + count)], skip) {
			return error('分離VODのPCMキュー境界が不正です。')
		}
		m.written += count
		if m.pending.len > 0 && m.written == m.pending_at + m.pending.len / 2 {
			m.pending = []i16{}
		}
	}
	remaining := if m.pending.len > 0 { m.audio_end - if m.pending_at > m.written {
			m.pending_at
		} else {
			m.written
		}
	 } else { i64(0)
	 }
	held := i64(queue.queued_frames()) + remaining
	if held > stream_audio_capacity {
		return error('分離VODのPCM予算を超えました。')
	}
	if held > m.max_pcm {
		m.max_pcm = int(held)
	}
}

fn (mut m SplitVodMux) accept_audio(event media.VodStreamAudio) ! {
	frame := event.frame
	first := split_vod_sample_clock(frame.pts, frame.timescale)!
	last := split_vod_sample_clock(frame.pts + i64(event.duration), frame.timescale)!
	expected := if m.first_seek_pcm > 0 { m.first_seek_pcm } else { stream_aac_frames }
	if frame.sample_rate != stream_rate || frame.channels != 2
		|| frame.pcm.len != 2 * expected || first != m.audio_end
		|| (m.first_seek_pcm > 0 && event.dts != frame.pts)
		|| last - first != expected || m.pending.len > 0 {
		return error('分離VODの音声形式または時刻が不正です。')
	}
	m.first_seek_pcm = 0
	m.audio_end = last
	m.pending_at = first
	m.pending = frame.pcm
}

fn (mut p SplitVodPlayback) accept_picture(mut mux SplitVodMux, event media.VodStreamVideo) ! {
	frame := event.frame
	first := split_vod_sample_clock(frame.pts, frame.timescale)!
	last := split_vod_sample_clock(frame.pts + i64(event.duration), frame.timescale)!
	if frame.width != stream_width || frame.height != stream_height || first != mux.video_end
		|| last - first !in [i64(1600), 1920] {
		return error('分離VODの映像形式または時刻が不正です。')
	}
	p.lock.lock()
	p.pictures << SplitVodPicture{frame, first, last}
	$if vod_dxgi_trace ? {
		if p.frame_trace != unsafe { nil } {
			id := local_vod_frame_id(first, last, p.origin)
			if id > 0 && id < p.frame_trace.frames.len {
				mut row := &p.frame_trace.frames[id]
				row.pts = first
				row.deadline = last
				row.queued_at = time.sys_mono_now()
				row.queued_cursor = p.origin + p.queue.read_frames()
			}
		}
	}
	p.lock.unlock()
	mux.video_end = last
}

fn (mut p SplitVodPlayback) decode() ! {
	if p.local_path == '' {
		return p.decode_input(SplitVodInput{}, 'master.m3u8')
	}
	mut source := localvod.open(p.local_path)!
	defer { source.close() }
	return p.decode_input(SplitVodInput{ local: source }, source.master)
}

fn (mut p SplitVodPlayback) decode_input(input SplitVodInput, master_uri string) ! {
	master := input.read_playlist(mut p, master_uri)!
	audio_name := if input.local != none {
		if master.variants.len != 1 || master.audio.len != 1 {
			return error('ローカル HLS は映像と外部音声が各 1 系統の素材に限定されます。')
		}
		master.audio[0].name
	} else {
		'Tone'
	}
	selection := media.select_split_vod(master, 0, audio_name)!
	video := input.open_lane(mut p, selection.video_uri, .avc)!
	audio := input.open_lane(mut p, selection.audio_uri, .aac)!
	mut stream := if point := p.point {
		media.new_split_vod_seek(video, audio, point.media_point(p.generation))!
	} else if input.local != none && p.x264_tail_compat {
		media.new_split_vod_stream_with_avc_options(video, audio, media.AvcDecoderOptions{
			allow_x264_cabac_padding_bit: true
		})!
	} else {
		media.new_split_vod_stream(video, audio)!
	}
	if p.seek_fixture {
		p.lock.lock()
		p.fixture_proved = true
		p.lock.unlock()
		$if stream_trace ? {
			println('splitseek proved ${p.generation}')
		}
	}
	mut mux := SplitVodMux{}
	defer {
		$if stream_trace ? {
			println('split budget ${mux.max_pictures} ${mux.max_pcm}')
			if p.seek_fixture {
				println('splitseek budget ${p.generation} ${mux.max_pictures} ${mux.max_pcm}')
			}
		}
	}
	for {
		p.epoch.check(p.generation)!
		if !mux.ready {
			if v := stream.source_start(.avc) {
				if a := stream.source_start(.aac) {
					if point := p.point {
						mux.video_start = point.first_picture
						mux.audio_start = point.sample
						mux.first_seek_pcm = point.first_pcm
					} else {
						mux.video_start = split_vod_sample_clock(v.ticks, v.timescale)!
						mux.audio_start = split_vod_sample_clock(a.ticks, a.timescale)!
					}
					mux.video_end = mux.video_start
					mux.audio_end = mux.audio_start
					mux.written = split_vod_min(mux.video_end, mux.audio_start)
					if mux.video_end - mux.written > stream_rate
						|| mux.audio_start - mux.written > stream_rate {
						return error('1秒を超えるトラック開始差には対応していません。')
					}
					p.lock.lock()
					p.origin = mux.written
					p.configured = true
					p.lock.unlock()
					mux.ready = true
					$if stream_trace ? {
						println('split origin ${mux.written} ${mux.video_end} ${mux.audio_start}')
					}
				}
			}
		}
		if mux.ready {
			video_done := stream.lane_drained(.avc)
			audio_done := stream.lane_drained(.aac)
			if (video_done && mux.video_end <= mux.audio_start)
				|| (audio_done && mux.audio_end <= mux.video_start) {
				return error('分離VODの共通再生区間がありません。')
			}
			mux.flush(mut p.queue, video_done, audio_done)!
			if p.queue.queued_frames() > stream_audio_capacity - 2 * stream_aac_frames {
				time.sleep(time.millisecond)
				continue
			}
		}
		occupied := p.occupancy()
		prior := stream.stats()
		event := stream.pull(media.split_vod_video_budget - occupied)!
		after := stream.stats()
		// A seek can decode and discard preroll while the downstream
		// queue is still empty. Use its measured simultaneous peak.
		if prior.video_decoded == 0 && after.video_decoded > 0 && p.point != none {
			mux.max_pictures = after.video_in_flight_max
		}
		match event {
			media.VodStreamNeed {
				if p.point != none && event.generation != p.generation {
					return error('シーク世代と断片要求が一致しません。')
				}
				$if stream_trace ? {
					println('split fetch ${int(event.codec)} ${event.segment.sequence} ${time.sys_mono_now()}')
					if p.seek_fixture {
						println('splitseek fetch ${p.generation} ${event.generation} ${event.segment.uri}')
						println('splitseek request ${p.generation} ${event.request_id} ${event.segment.uri}')
					}
				}
				lane := if event.codec == .avc { selection.video_uri } else { selection.audio_uri }
				data := input.read(mut p, lane, event.segment.uri, '.m4s', stream_fragment_cap,
					event.request_id)!
				p.epoch.check(p.generation)!
				stream.supply(event, data)!
			}
			media.VodStreamBlocked {
				p.lock.lock()
				p.preroll_blocked = true
				p.lock.unlock()
				time.sleep(time.millisecond)
			}
			media.VodStreamVideo {
				if prior.video_decoded != 0 || p.point == none {
					held := occupied + prior.video_held + after.video_decoded - prior.video_decoded
					if held > mux.max_pictures {
						mux.max_pictures = held
					}
				}
				p.accept_picture(mut mux, event)!
			}
			media.VodStreamAudio {
				$if stream_trace ? {
					if mux.first_seek_pcm > 0 {
						// The committed decoder counts one preroll plus its first output AU.
						println('splitseek preroll ${p.generation} ${after.audio_decoded - 1}')
					}
				}
				mux.accept_audio(event)!
			}
			media.VodStreamEnd {
				// Both lane tails are now known. Only the later end remains.
				mux.flush(mut p.queue, mux.video_end <= mux.audio_end, true)!
				end := if mux.video_end > mux.audio_end { mux.video_end } else { mux.audio_end }
				if mux.pending.len != 0 || mux.written != end {
					return error('分離VODの終端を出力できません。')
				}
				$if stream_trace ? {
					println('split eof ${time.sys_mono_now()} ${end} ${p.queue.read_frames()}')
				}
				return
			}
		}
	}
}

fn split_vod_worker(mut p SplitVodPlayback) {
	mut failure := ''
	p.decode() or { failure = err.msg() }
	p.queue.finish_input()
	p.lock.lock()
	p.finished = true
	p.failure = failure
	p.lock.unlock()
	$if stream_trace ? {
		if failure != '' {
			println('split error ${time.sys_mono_now()} ${p.queue.read_frames()} ${failure}')
			if p.seek_fixture {
				println('splitseek error ${p.generation} ${failure}')
			}
		}
	}
}
