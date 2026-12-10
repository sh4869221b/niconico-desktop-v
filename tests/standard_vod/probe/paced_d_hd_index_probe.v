module main

import media
import os
import strconv
import time

const pace_audio_capacity = 8
const pace_header = 'dts,pts,duration,scale,decode_ns,ready_ns,deadline_ns,consume_ns,credit_wait_ns,reorder_pending'

struct PaceStamp {
	dts         i64
	pts         i64
	duration    u32
	scale       u32
	decoded     i64
	credit_wait i64
}

struct PaceVideo {
	frame media.VideoFrame
	stamp PaceStamp
mut:
	ready   i64
	pending int
}

struct PaceAudio {
	frame media.AudioFrame
	stamp PaceStamp
	ready i64
}

struct PaceClock {
	start  i64
	origin i64
}

fn pace_now() i64 {
	return i64(time.sys_mono_now())
}

fn pace_ns(ticks i64, scale u32) i64 {
	// These fixed fixtures are checked before timestamps reach the clock.
	return ticks * 1_000_000_000 / i64(scale)
}

fn pace_credit(credits chan int) i64 {
	mut token := 0
	if credits.try_pop(mut token) == .success {
		return 0
	}
	start := pace_now()
	_ = <-credits
	return pace_now() - start
}

fn pace_stamp(sample media.Sample, decoded i64, wait_ns i64, scale u32, duration u32) !PaceStamp {
	check(sample.timescale == scale && sample.duration == duration && sample.pts >= 0
		&& sample.pts < i64(scale) * 26, 'unexpected paced sample clock')!
	return PaceStamp{
		dts:         sample.dts
		pts:         sample.pts
		duration:    duration
		scale:       scale
		decoded:     decoded
		credit_wait: wait_ns
	}
}

fn produce_paced_video(root string, playlist media.Playlist, track media.Track,
	capacity int, credits chan int, output chan PaceVideo, prefill chan i64) ! {
	profile := native_probe_video(720, true, false)
	mut decoder := media.new_avc_decoder_with_options(track, profile.avc)!
	mut pending := []PaceVideo{cap: capacity}
	mut count := 0
	mut next_dts := ?i64(none)
	mut next_pts := ?i64(none)
	mut first_pts := i64(-1)
	for index, segment in playlist.segments {
		request := IndexedRequest{ generation: 1, fragment: index }
		mut source := open_indexed_file(indexed_sample_path(root, segment.uri)!, request, track)!
		defer { source.close() }
		after_dts, after_pts := indexed_timeline(source.spans, next_dts, next_pts)!
		mut display := after_pts - i64(source.spans.len) * 512
		if first_pts < 0 {
			first_pts = display
		}
		check(source.spans.len <= max_soak_video_pictures - count, 'too many paced pictures')!
		for i in 0 .. source.spans.len {
			wait_ns := pace_credit(credits)
			sample := source.read_au(request, i)!
			frame := decoder.decode(sample)!
			stamp := pace_stamp(sample, pace_now(), wait_ns, 15360, 512)!
			check(frame.pts == sample.pts && frame.timescale == sample.timescale
				&& frame.width == 1280 && frame.height == 720, 'unexpected paced picture')!
			pending << PaceVideo{ frame: frame, stamp: stamp }
			for {
				mut at := -1
				for slot, candidate in pending {
					if candidate.stamp.pts == display {
						at = slot
						break
					}
				}
				if at < 0 {
					break
				}
				mut item := pending[at]
				pending.delete(at)
				item.pending = pending.len
				item.ready = pace_now()
				output <- item
				display += 512
			}
			check(pending.len < capacity, 'picture reorder exceeds paced queue capacity')!
			count++
			if count == capacity {
				prefill <- pace_ns(first_pts, 15360)
			}
		}
		source.verify()!
		check(display == after_pts && pending.len == 0, 'incomplete paced fragment presentation')!
		next_dts = after_dts
		next_pts = after_pts
	}
	check(count == max_soak_video_pictures, 'incomplete paced video')!
	output.close()
}

fn produce_paced_audio(root string, input media.SplitVodRendition, credits chan int,
	output chan PaceAudio, prefill chan i64) ! {
	mut rendition := input
	mut decoder := media.new_aac_decoder(rendition.track()!)!
	mut count := 0
	mut first_pts := i64(0)
	for {
		segment := rendition.next_segment() or { break }
		data := read_resource(root, segment.uri, '.m4s', max_segment_bytes)!
		samples := rendition.demux_next(data)!
		check(samples.len <= max_soak_audio_units - count, 'too many paced audio units')!
		for sample in samples {
			wait_ns := pace_credit(credits)
			frame := decoder.decode(sample)!
			stamp := pace_stamp(sample, pace_now(), wait_ns, 48000, 1024)!
			check(frame.pts == sample.pts && frame.timescale == sample.timescale && frame.sample_rate == 48000
				&& frame.pcm.len == 2048 && frame.channels == 2, 'unexpected paced audio frame')!
			if count == 0 {
				first_pts = sample.pts
			}
			check(sample.dts == sample.pts && sample.pts == first_pts + i64(count) * 1024,
				'discontinuous paced audio clock')!
			output <- PaceAudio{ frame: frame, stamp: stamp, ready: pace_now() }
			count++
			if count == pace_audio_capacity {
				prefill <- pace_ns(first_pts, 48000)
			}
		}
	}
	check(count >= pace_audio_capacity, 'incomplete paced audio')!
	output.close()
}

fn pace_wait(clock PaceClock, stamp PaceStamp) (i64, i64) {
	deadline := clock.start + pace_ns(stamp.pts, stamp.scale) - clock.origin
	for {
		left := deadline - pace_now()
		if left <= 0 {
			return deadline, pace_now()
		}
		time.sleep(left)
	}
	return 0, 0
}

fn pace_record(mut file os.File, stamp PaceStamp, ready i64, deadline i64, consumed i64,
	pending int, base i64) ! {
	file.writeln('${stamp.dts},${stamp.pts},${stamp.duration},${stamp.scale},${stamp.decoded - base},${ready - base},${deadline - base},${consumed - base},${stamp.credit_wait},${pending}')!
}

fn consume_paced_video(directory string, input chan PaceVideo, credits chan int,
	start chan PaceClock, base i64, audit bool) ! {
	mut trace := os.create(os.join_path(directory, 'video-paced.csv'))!
	defer { trace.close() }
	mut hashes := if audit {
		os.create(os.join_path(directory, 'video.sha256'))!
	} else {
		os.File{}
	}
	defer { if audit { hashes.close() } }
	trace.writeln(pace_header)!
	clock := <-start
	mut checksum := u64(0)
	for {
		picture := <-input or { break }
		deadline, consumed := pace_wait(clock, picture.stamp)
		checksum += u64(picture.frame.y[460800]) + picture.frame.cb[57600] + picture.frame.cr[57600]
		if audit {
			hashes.writeln('${picture.stamp.pts} ${picture_digest_at_size(picture.frame, 1280, 720)!}')!
		}
		pace_record(mut trace, picture.stamp, picture.ready, deadline, consumed, picture.pending,
			base)!
		credits <- 1
	}
	println('video_sink_checksum=${checksum}')
}

fn consume_paced_audio(directory string, input chan PaceAudio, credits chan int,
	start chan PaceClock, base i64, audit bool) ! {
	mut trace := os.create(os.join_path(directory, 'audio-paced.csv'))!
	defer { trace.close() }
	mut pcm_file := if audit {
		os.create(os.join_path(directory, 'audio.s16le'))!
	} else {
		os.File{}
	}
	defer { if audit { pcm_file.close() } }
	mut pcm := []u8{len: 4096}
	trace.writeln(pace_header)!
	clock := <-start
	mut checksum := i64(0)
	for {
		audio := <-input or { break }
		deadline, consumed := pace_wait(clock, audio.stamp)
		checksum += audio.frame.pcm[1024]
		if audit {
			write_pcm(mut pcm_file, audio.frame, mut pcm)!
		}
		pace_record(mut trace, audio.stamp, audio.ready, deadline, consumed, 0, base)!
		credits <- 1
	}
	println('audio_sink_checksum=${checksum}')
}

fn paced_command(root string, directory string, capacity_arg string, audit bool) ! {
	capacity := strconv.atoi(capacity_arg)!
	check(capacity in [4, 8, 12], 'invalid paced video capacity')!
	master := read_playlist(root, 'master.m3u8')!
	selection := media.select_split_vod(master, 0, 'audio_1')!
	playlist := read_playlist(root, selection.video_uri)!
	video := open_lane_for_mode(root, selection.video_uri, .avc, true)!
	track := video.track()!
	audio := open_lane_for_mode(root, selection.audio_uri, .aac, true)!
	check(!os.exists(directory) && !os.is_link(directory), 'output directory must be new')!
	os.mkdir(directory, mode: 0o700)!
	video_credits := chan int{cap: capacity}
	audio_credits := chan int{cap: pace_audio_capacity}
	for _ in 0 .. capacity { video_credits <- 1 }
	for _ in 0 .. pace_audio_capacity { audio_credits <- 1 }
	video_frames := chan PaceVideo{cap: capacity}
	audio_frames := chan PaceAudio{cap: pace_audio_capacity}
	video_prefill := chan i64{cap: 1}
	audio_prefill := chan i64{cap: 1}
	video_start := chan PaceClock{cap: 1}
	audio_start := chan PaceClock{cap: 1}
	base := pace_now()
	video_sink := spawn fn (dir string, input chan PaceVideo, credits chan int, start chan PaceClock, base i64, audit bool) {
		consume_paced_video(dir, input, credits, start, base, audit) or { pace_fail(err) }
	}(directory, video_frames, video_credits, video_start, base, audit)
	audio_sink := spawn fn (dir string, input chan PaceAudio, credits chan int, start chan PaceClock, base i64, audit bool) {
		consume_paced_audio(dir, input, credits, start, base, audit) or { pace_fail(err) }
	}(directory, audio_frames, audio_credits, audio_start, base, audit)
	video_source := spawn fn (root string, playlist media.Playlist, track media.Track, capacity int, credits chan int, output chan PaceVideo, prefill chan i64) {
		produce_paced_video(root, playlist, track, capacity, credits, output, prefill) or { pace_fail(err) }
	}(root, playlist, track, capacity, video_credits, video_frames, video_prefill)
	audio_source := spawn fn (root string, audio media.SplitVodRendition, credits chan int, output chan PaceAudio, prefill chan i64) {
		produce_paced_audio(root, audio, credits, output, prefill) or { pace_fail(err) }
	}(root, audio, audio_credits, audio_frames, audio_prefill)
	video_origin := <-video_prefill
	audio_origin := <-audio_prefill
	origin := if video_origin < audio_origin { video_origin } else { audio_origin }
	clock := PaceClock{ start: pace_now(), origin: origin }
	println('startup_ns=${clock.start - base} capacity=${capacity} audio_capacity=${pace_audio_capacity}')
	video_start <- clock
	audio_start <- clock
	video_source.wait()
	audio_source.wait()
	video_sink.wait()
	audio_sink.wait()
	print_soak_rss()
}

fn pace_fail(err IError) {
	eprintln(err.msg())
	exit(1)
}
