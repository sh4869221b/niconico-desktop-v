module main

import media
import os
import strconv
import time

const pace_audio_capacity = 8
const pace_header = 'dts,pts,duration,scale,decode_ns,ready_ns,deadline_ns,consume_ns,credit_wait_ns,reorder_pending,decode_cpu_ns,decode_wall_ns'

struct PaceStamp {
	dts         i64
	pts         i64
	duration    u32
	scale       u32
	decoded     i64
	credit_wait i64
	decode_cpu  i64
	decode_wall i64
}

struct PaceTiming {
	ready    i64
	deadline i64
	consumed i64
	pending  int
	stamp    PaceStamp
}

struct PaceSinkReport {
	rows       []PaceTiming
	checksum   i64
	thread_cpu i64
}

struct PaceWorkerCost {
	thread_cpu i64
	input_cpu  i64
	input_wall i64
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
	start   i64
	origin  i64
	unpaced bool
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

fn pace_stamp(sample media.Sample, decoded i64, wait_ns i64, scale u32, duration u32, decode_cpu i64, decode_wall i64) !PaceStamp {
	check(sample.timescale == scale && sample.duration == duration && sample.pts >= 0
		&& sample.pts < i64(scale) * 26, 'unexpected paced sample clock')!
	return PaceStamp{
		dts:         sample.dts
		pts:         sample.pts
		duration:    duration
		scale:       scale
		decoded:     decoded
		credit_wait: wait_ns
		decode_cpu:  decode_cpu
		decode_wall: decode_wall
	}
}

fn produce_paced_video(root string, playlist media.Playlist, track media.Track,
	capacity int, credits chan int, output chan PaceVideo, prefill chan i64, cpu int, profile ProbeVideo) !PaceWorkerCost {
	pace_pin(cpu)!
	thread_start := pace_thread_ns()
	mut input_cpu := i64(0)
	mut input_wall := i64(0)
	mut decoder := media.new_avc_decoder_with_options(track, profile.avc)!
	mut pending := []PaceVideo{cap: capacity}
	mut count := 0
	mut next_dts := ?i64(none)
	mut next_pts := ?i64(none)
	mut first_pts := i64(-1)
	for index, segment in playlist.segments {
		io_start := pace_now()
		io_cpu_start := pace_sample_cpu()
		request := IndexedRequest{ generation: 1, fragment: index }
		mut source := open_indexed_file(indexed_sample_path(root, segment.uri)!, request, track)!
		defer { source.close() }
		after_dts, after_pts := indexed_timeline(source.spans, next_dts, next_pts)!
		mut display := after_pts - i64(source.spans.len) * 512
		input_cpu += pace_sample_cpu() - io_cpu_start
		input_wall += pace_now() - io_start
		if first_pts < 0 {
			first_pts = display
		}
		check(source.spans.len <= max_soak_video_pictures - count, 'too many paced pictures')!
		for i in 0 .. source.spans.len {
			wait_ns := pace_credit(credits)
			io_wall := pace_now()
			io_cpu := pace_sample_cpu()
			sample := source.read_au(request, i)!
			input_cpu += pace_sample_cpu() - io_cpu
			input_wall += pace_now() - io_wall
			decode_start := pace_now()
			decode_cpu := pace_sample_cpu()
			frame := decoder.decode(sample)!
			end_cpu := pace_sample_cpu()
			decoded := pace_now()
			stamp := pace_stamp(sample, decoded, wait_ns, 15360, 512, end_cpu - decode_cpu,
				decoded - decode_start)!
			check(frame.pts == sample.pts && frame.timescale == sample.timescale
				&& frame.width == profile.width && frame.height == profile.height, 'unexpected paced picture')!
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
		verify_start := pace_now()
		verify_cpu := pace_sample_cpu()
		source.verify()!
		input_cpu += pace_sample_cpu() - verify_cpu
		input_wall += pace_now() - verify_start
		check(display == after_pts && pending.len == 0, 'incomplete paced fragment presentation')!
		next_dts = after_dts
		next_pts = after_pts
	}
	check(count == max_soak_video_pictures, 'incomplete paced video')!
	output.close()
	return PaceWorkerCost{
		thread_cpu: pace_thread_ns() - thread_start
		input_cpu:  input_cpu
		input_wall: input_wall
	}
}

fn produce_paced_audio(root string, input media.SplitVodRendition, credits chan int,
	output chan PaceAudio, prefill chan i64, cpu int) !PaceWorkerCost {
	pace_pin(cpu)!
	thread_start := pace_thread_ns()
	mut input_cpu := i64(0)
	mut input_wall := i64(0)
	mut rendition := input
	mut decoder := media.new_aac_decoder(rendition.track()!)!
	mut count := 0
	mut first_pts := i64(0)
	for {
		segment := rendition.next_segment() or { break }
		io_start := pace_now()
		io_cpu_start := pace_sample_cpu()
		data := read_resource(root, segment.uri, '.m4s', max_segment_bytes)!
		samples := rendition.demux_next(data)!
		input_cpu += pace_sample_cpu() - io_cpu_start
		input_wall += pace_now() - io_start
		check(samples.len <= max_soak_audio_units - count, 'too many paced audio units')!
		for sample in samples {
			wait_ns := pace_credit(credits)
			decode_start := pace_now()
			decode_cpu := pace_sample_cpu()
			frame := decoder.decode(sample)!
			end_cpu := pace_sample_cpu()
			decoded := pace_now()
			stamp := pace_stamp(sample, decoded, wait_ns, 48000, 1024, end_cpu - decode_cpu,
				decoded - decode_start)!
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
	return PaceWorkerCost{
		thread_cpu: pace_thread_ns() - thread_start
		input_cpu:  input_cpu
		input_wall: input_wall
	}
}

fn pace_wait(clock PaceClock, stamp PaceStamp, timer voidptr) !(i64, i64) {
	if clock.unpaced {
		now := pace_now()
		return now, now
	}
	deadline := clock.start + pace_ns(stamp.pts, stamp.scale) - clock.origin
	for {
		left := deadline - pace_now()
		if left <= 0 {
			return deadline, pace_now()
		}
		pace_sleep(timer, left)!
	}
	return 0, 0
}

fn write_pace_trace(directory string, lane string, rows []PaceTiming, base i64) ! {
	mut file := os.create(os.join_path(directory, '${lane}-paced.csv'))!
	defer { file.close() }
	file.writeln(pace_header)!
	for row in rows {
		stamp := row.stamp
		file.writeln('${stamp.dts},${stamp.pts},${stamp.duration},${stamp.scale},${stamp.decoded - base},${row.ready - base},${row.deadline - base},${row.consumed - base},${stamp.credit_wait},${row.pending},${stamp.decode_cpu},${stamp.decode_wall}')!
	}
}

fn consume_paced_video(directory string, input chan PaceVideo, credits chan int,
	start chan PaceClock, audit bool, cpu int, profile ProbeVideo) !PaceSinkReport {
	pace_pin(cpu)!
	thread_start := pace_thread_ns()
	timer := pace_timer()!
	defer { pace_close_timer(timer) }
	mut rows := []PaceTiming{cap: max_soak_video_pictures}
	mut hashes := if audit {
		os.create(os.join_path(directory, 'video.sha256'))!
	} else {
		os.File{}
	}
	defer { if audit { hashes.close() } }
	mid := profile.width * profile.height / 2
	clock := <-start
	mut checksum := i64(0)
	for {
		picture := <-input or { break }
		deadline, consumed := pace_wait(clock, picture.stamp, timer)!
		checksum += i64(picture.frame.y[mid]) + picture.frame.cb[mid / 8] + picture.frame.cr[mid / 8]
		if audit {
			hashes.writeln('${picture.stamp.pts} ${picture_digest_at_size(picture.frame, profile.width, profile.height)!}')!
		}
		rows << PaceTiming{
			stamp:    picture.stamp
			ready:    picture.ready
			deadline: deadline
			consumed: consumed
			pending:  picture.pending
		}
		credits <- 1
	}
	return PaceSinkReport{ rows: rows, checksum: checksum, thread_cpu: pace_thread_ns() - thread_start }
}

fn consume_paced_audio(directory string, input chan PaceAudio, credits chan int,
	start chan PaceClock, audit bool, cpu int) !PaceSinkReport {
	pace_pin(cpu)!
	thread_start := pace_thread_ns()
	timer := pace_timer()!
	defer { pace_close_timer(timer) }
	mut rows := []PaceTiming{cap: max_soak_audio_units}
	mut pcm_file := if audit {
		os.create(os.join_path(directory, 'audio.s16le'))!
	} else {
		os.File{}
	}
	defer { if audit { pcm_file.close() } }
	mut pcm := []u8{len: 4096}
	clock := <-start
	mut checksum := i64(0)
	for {
		audio := <-input or { break }
		deadline, consumed := pace_wait(clock, audio.stamp, timer)!
		checksum += audio.frame.pcm[1024]
		if audit {
			write_pcm(mut pcm_file, audio.frame, mut pcm)!
		}
		rows << PaceTiming{ stamp: audio.stamp, ready: audio.ready, deadline: deadline, consumed: consumed }
		credits <- 1
	}
	return PaceSinkReport{ rows: rows, checksum: checksum, thread_cpu: pace_thread_ns() - thread_start }
}

fn paced_command(root string, directory string, capacity_arg string, audit bool, video_cpu int, audio_cpu int, isolated string, profile ProbeVideo) ! {
	check(video_cpu >= -1 && video_cpu < 1024 && audio_cpu >= -1 && audio_cpu < 1024,
		'invalid paced CPU number')!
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
	video_sink := spawn fn (dir string, input chan PaceVideo, credits chan int, start chan PaceClock, audit bool, cpu int, profile ProbeVideo) PaceSinkReport {
		return consume_paced_video(dir, input, credits, start, audit, cpu, profile) or {
			pace_fail(err)
			PaceSinkReport{}
		}
	}(directory, video_frames, video_credits, video_start, audit, video_cpu, profile)
	audio_sink := spawn fn (dir string, input chan PaceAudio, credits chan int, start chan PaceClock, audit bool, cpu int) PaceSinkReport {
		return consume_paced_audio(dir, input, credits, start, audit, cpu) or {
			pace_fail(err)
			PaceSinkReport{}
		}
	}(directory, audio_frames, audio_credits, audio_start, audit, audio_cpu)
	video_source := spawn fn (root string, playlist media.Playlist, track media.Track, capacity int, credits chan int, output chan PaceVideo, prefill chan i64, cpu int, enabled bool, profile ProbeVideo) PaceWorkerCost {
		if !enabled {
			output.close()
			prefill <- 0
			return PaceWorkerCost{}
		}
		return produce_paced_video(root, playlist, track, capacity, credits, output, prefill, cpu, profile) or {
			pace_fail(err)
			PaceWorkerCost{}
		}
	}(root, playlist, track, capacity, video_credits, video_frames, video_prefill, video_cpu, isolated != 'aac', profile)
	audio_source := spawn fn (root string, audio media.SplitVodRendition, credits chan int, output chan PaceAudio, prefill chan i64, cpu int, enabled bool) PaceWorkerCost {
		if !enabled {
			output.close()
			prefill <- 0
			return PaceWorkerCost{}
		}
		return produce_paced_audio(root, audio, credits, output, prefill, cpu) or {
			pace_fail(err)
			PaceWorkerCost{}
		}
	}(root, audio, audio_credits, audio_frames, audio_prefill, audio_cpu, isolated != 'avc')
	video_origin := <-video_prefill
	audio_origin := <-audio_prefill
	origin := if video_origin < audio_origin { video_origin } else { audio_origin }
	clock := PaceClock{ start: pace_now(), origin: origin, unpaced: isolated != '' }
	video_start <- clock
	audio_start <- clock
	video_cost := video_source.wait()
	audio_cost := audio_source.wait()
	video_report := video_sink.wait()
	audio_report := audio_sink.wait()
	wall := pace_now() - base
	println('startup_ns=${clock.start - base} capacity=${capacity} audio_capacity=${pace_audio_capacity}')
	println('wall_ns=${wall} video_cpu=${video_cpu} audio_cpu=${audio_cpu}')
	println('video_worker_cpu_ns=${video_cost.thread_cpu} video_input_cpu_ns=${video_cost.input_cpu} video_input_wall_ns=${video_cost.input_wall} video_sink_cpu_ns=${video_report.thread_cpu} video_sink_checksum=${video_report.checksum}')
	println('audio_worker_cpu_ns=${audio_cost.thread_cpu} audio_input_cpu_ns=${audio_cost.input_cpu} audio_input_wall_ns=${audio_cost.input_wall} audio_sink_cpu_ns=${audio_report.thread_cpu} audio_sink_checksum=${audio_report.checksum}')
	pace_rss()!
	write_pace_trace(directory, 'video', video_report.rows, base)!
	write_pace_trace(directory, 'audio', audio_report.rows, base)!
}

fn paced_args(args []string) ! {
	video_cpu := if args.len == 7 { strconv.atoi(args[5])! } else { -1 }
	audio_cpu := if args.len == 7 { strconv.atoi(args[6])! } else { -1 }
	isolated := match args[1] {
		'--profile-720p-avc' { 'avc' }
		'--profile-720p-aac' { 'aac' }
		else { '' }
	}
	height := if args[1].starts_with('--paced-1080p') { 1080 } else { 720 }
	paced_command(os.real_path(args[2]), args[3], args[4], args[1].ends_with('-audit'),
		video_cpu, audio_cpu, isolated, native_probe_video(height, true, false))!
}

fn pace_fail(err IError) {
	eprintln(err.msg())
	exit(1)
}
