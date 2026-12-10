module main

import math
import media
import os
import strconv
import time

fn indexed_timeline(spans []media.DiagnosticVideoSpan, next_dts ?i64, next_pts ?i64) !(i64, i64) {
	mut dts := next_dts or { spans[0].sample.dts }
	mut order := []media.Sample{cap: spans.len}
	for span in spans {
		sample := span.sample
		end_limit := i64(9223372036854775807) - i64(sample.duration)
		check(sample.dts == dts && sample.dts <= end_limit && sample.pts <= end_limit,
			'indexed MP4 decode timeline discontinuity')!
		dts += i64(sample.duration)
		order << sample
	}
	order.sort(a.pts < b.pts)
	mut pts := next_pts or { order[0].pts }
	for sample in order {
		check(sample.pts == pts, 'indexed MP4 presentation timeline discontinuity')!
		pts += i64(sample.duration)
	}
	return dts, pts
}

struct IndexedStats {
mut:
	read_ns   i64
	decode_ns i64
	frame_ns  []i64
	frames    int
	peak_moof int
	peak_au   int
	peak_read int
	next_dts  ?i64
	next_pts  ?i64
}

fn (s &IndexedStats) report() {
	println('indexed_frames=${s.frames} indexed_read_ns=${s.read_ns} avc_ns=${s.decode_ns} max_moof=${s.peak_moof} max_au=${s.peak_au} max_read=${s.peak_read}')
	if s.frame_ns.len != 0 {
		mut ordered := s.frame_ns.clone()
		ordered.sort()
		rank95 := (95 * ordered.len + 99) / 100
		println('avc_frame_p95_ns=${ordered[rank95 - 1]}')
	}
}

fn indexed_decode_fragment(root string, name string, current IndexedRequest, track media.Track, profile ProbeVideo, remaining int, bench bool, mut decoder media.AvcDecoder, mut stats IndexedStats, mut packets os.File, mut output os.File, mut trace os.File) ! {
	mut sw := time.new_stopwatch()
	mut fragment := open_indexed_file(indexed_sample_path(root, name)!, current, track)!
	defer { fragment.close() }
	check(bench || fragment.spans.len <= remaining, 'indexed picture count exceeded')!
	dts, pts := indexed_timeline(fragment.spans, stats.next_dts, stats.next_pts)!
	stats.next_dts = dts
	stats.next_pts = pts
	stats.read_ns += sw.elapsed().nanoseconds()
	stats.peak_moof = math.max(stats.peak_moof, fragment.moof_bytes)
	mut pictures := []PictureDigest{}
	mut matched := []media.Sample{}
	mut times := []i64{cap: math.min(remaining, fragment.spans.len)}
	mut failure := ''
	for index in 0 .. math.min(remaining, fragment.spans.len) {
		sw = time.new_stopwatch()
		sample := fragment.read_au(current, index)!
		stats.read_ns += sw.elapsed().nanoseconds()
		stats.peak_au = math.max(stats.peak_au, sample.data.len)
		sw = time.new_stopwatch()
		frame := decoder.decode(sample) or {
			failure = 'indexed AVC fragment=${name} au=${index + 1} dts=${sample.dts}: ${err.msg()}'
			break
		}
		times << sw.elapsed().nanoseconds()
		check(frame.width == profile.width && frame.height == profile.height && frame.pts == sample.pts
			&& frame.timescale == sample.timescale, 'unexpected indexed AVC frame geometry or clock')!
		if !bench {
			digest := picture_digest_at_size(frame, profile.width, profile.height)!
			pictures << PictureDigest{frame.pts, digest}
			matched << fragment.spans[index].sample
		}
	}
	fragment.verify()!
	stats.peak_read = math.max(stats.peak_read, fragment.peak_read)
	stats.frame_ns << times
	stats.frames += times.len
	for i, elapsed in times {
		stats.decode_ns += elapsed
		sample := fragment.spans[i].sample
		trace.writeln('${sample.dts},${sample.pts},${elapsed}')!
	}
	for sample in matched {
		record_packet(mut packets, 'video', sample)!
	}
	pictures.sort(a.pts < b.pts)
	for picture in pictures {
		output.writeln('${picture.pts} ${picture.hash}')!
	}
	if failure != '' {
		return error(failure)
	}
}

fn indexed_command(root string, directory string, height int, count_arg string) ! {
	master := read_playlist(root, 'master.m3u8')!
	selection := media.select_split_vod(master, 0, 'audio_1')!
	playlist := read_playlist(root, selection.video_uri)!
	rendition := open_lane_for_mode(root, selection.video_uri, .avc, true)!
	track := rendition.track()!
	bench := count_arg != ''
	count := if bench { strconv.atoi(count_arg)! } else { max_soak_video_pictures }
	check(count > 0 && count <= max_soak_video_pictures, 'invalid indexed picture count')!
	profile := native_probe_video(height, true, false)
	mut decoder := media.new_avc_decoder_with_options(track, profile.avc)!
	check(!os.exists(directory) && !os.is_link(directory), 'output directory must be new')!
	os.mkdir(directory, mode: 0o700)!
	mut packets := os.create(os.join_path(directory, 'packets.csv'))!
	defer { packets.close() }
	mut output := os.create(os.join_path(directory, 'video.sha256'))!
	defer { output.close() }
	mut trace := os.create(os.join_path(directory, 'avc-frame-times.csv'))!
	defer { trace.close() }
	trace.writeln('dts,pts,avc_ns')!
	mut stats := IndexedStats{}
	defer { stats.report() }
	for index, segment in playlist.segments {
		request := IndexedRequest{ generation: 1, fragment: index }
		indexed_decode_fragment(root, segment.uri, request, track, profile, count - stats.frames,
			bench, mut decoder, mut stats, mut packets, mut output, mut trace)!
		if stats.frames == count {
			check(bench || index + 1 == playlist.segments.len, 'indexed picture count exceeded')!
			break
		}
	}
	if bench {
		check(stats.frames == count, 'indexed timing prefix ended early')!
	}
}
