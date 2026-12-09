module main

import encoding.binary
import media
import sync.stdatomic

$if stream_perf ? {
	import os
}

const stream_width = 640
const stream_height = 360
const stream_rate = 48_000
const stream_segment_frames = 76_800
const stream_segment_ns = i64(1_600_000_000)
const stream_picture_count = 4
const stream_prefetch_slots = 2
const stream_max_segments = 40
const stream_aac_frames = 1024

@[heap]
struct StreamEpoch {
mut:
	value u64
}

fn (epoch &StreamEpoch) check(generation u64) ! {
	if stdatomic.load_u64(&epoch.value) != generation {
		return error('stream request cancelled')
	}
}

// The synthetic profiles all use four independent pictures per fragment.
struct StreamLayout {
	timescale     u32 = 5
	picture_ticks int = 2
}

fn stream_layout(timescale u32) !StreamLayout {
	match timescale {
		5 {
			return StreamLayout{}
		}
		25, 30 {
			return StreamLayout{
				timescale:     timescale
				picture_ticks: 1
			}
		}
		else {
			return error('unsupported loopback video timescale')
		}
	}
}

fn (layout StreamLayout) fragment_frames() int {
	return stream_rate * stream_picture_count * layout.picture_ticks / int(layout.timescale)
}

fn (layout StreamLayout) boundary(number int) i64 {
	return presentation_ns(i64(number) * layout.fragment_frames(), stream_rate)
}

// Invert the floored nanoseconds used by presentation_ns, including exact
// boundaries such as 133333333 ns == audio frame 6400 in the 30 fps profile.
fn stream_frame_at(position i64) i64 {
	return ((position + 1) * stream_rate - 1) / ns_per_second
}

struct StreamIndex {
	count  int
	init   media.InitSegment
	layout StreamLayout
}

fn (index StreamIndex) duration() i64 {
	return index.layout.boundary(index.count)
}

fn (index StreamIndex) segment_at(position i64) int {
	return min_int(index.count - 1, int(stream_frame_at(position) / index.layout.fragment_frames()))
}

fn stream_segment_count(data string, layout StreamLayout) !int {
	playlist := media.parse_playlist(data)!
	if playlist.kind != .media || !playlist.end_list || playlist.segments.len == 0
		|| playlist.segments.len > stream_max_segments {
		return error('unsupported loopback playlist')
	}
	duration_us := (i64(layout.fragment_frames()) * 1_000_000 + stream_rate / 2) / stream_rate
	for i, segment in playlist.segments {
		if segment.sequence != u64(i) || segment.init_uri != 'init.mp4'
			|| segment.uri != 'seg${i}.m4s' || segment.duration != f64(duration_us) / 1_000_000
			|| segment.discontinuity {
			return error('unsupported loopback segment index')
		}
	}
	return playlist.segments.len
}

fn stream_init(data []u8) !media.InitSegment {
	init := media.parse_init(data)!
	if init.tracks.len != 2 || init.tracks[0].codec != .avc || init.tracks[1].codec != .aac
		|| init.tracks[1].timescale != stream_rate || init.tracks[0].config.len < 5
		|| init.tracks[0].config[4] & 3 != 3 {
		return error('unsupported loopback initialization')
	}
	_ := stream_layout(init.tracks[0].timescale)!
	return init
}

struct StreamPicture {
	pts_ns i64
	end_ns i64
	frame  media.VideoFrame
}

struct StreamSegment {
	number   int
	pictures []StreamPicture
	pcm      []i16
}

// Check the first access unit contains an IDR. The strict decoder still validates
// framing, headers, and the supported number and type of slices.
fn stream_starts_at_idr(sample media.Sample) bool {
	if !sample.sync {
		return false
	}
	mut offset := 0
	for offset + 4 < sample.data.len {
		size := int(binary.big_endian_u32(sample.data[offset..offset + 4]))
		offset += 4
		if size <= 0 || size > sample.data.len - offset {
			return false
		}
		kind := sample.data[offset] & 31
		if kind >= 1 && kind <= 5 {
			return kind == 5
		}
		offset += size
	}
	return false
}

struct StreamVideoPart {
	pictures []StreamPicture
	wall_ns  u64
	cpu_ns   u64
}

fn decode_stream_video(track media.Track, samples []media.Sample, layout StreamLayout, number int,
	epoch &StreamEpoch, generation u64) !StreamVideoPart {
	started := stream_perf_now()
	cpu_started := stream_perf_thread_cpu()
	mut avc := media.new_avc_decoder(track)!
	mut pictures := []StreamPicture{cap: stream_picture_count}
	base := i64(number * stream_picture_count * layout.picture_ticks)
	for sample in samples {
		if sample.track_id != track.id {
			continue
		}
		epoch.check(generation)!
		if pictures.len >= stream_picture_count
			|| sample.duration != u32(layout.picture_ticks)
			|| sample.dts != base + pictures.len * layout.picture_ticks
			|| (pictures.len == 0 && !stream_starts_at_idr(sample)) {
			return error('loopback video requires an independent GOP and continuous DTS')
		}
		start, end := demo_sample_times(sample)!
		frame := avc.decode(sample)!
		if frame.width != stream_width || frame.height != stream_height {
			return error('unsupported loopback picture dimensions')
		}
		pictures << StreamPicture{
			pts_ns: start
			end_ns: end
			frame:  frame
		}
	}
	if pictures.len != stream_picture_count {
		return error('incomplete loopback presentation segment')
	}
	pictures.sort(a.pts_ns < b.pts_ns)
	for i, picture in pictures {
		tick := base + i * layout.picture_ticks
		if picture.pts_ns != presentation_ns(tick, layout.timescale)
			|| picture.end_ns != presentation_ns(tick + layout.picture_ticks, layout.timescale) {
			return error('noncontiguous loopback presentation timestamps')
		}
	}
	return StreamVideoPart{
		pictures: pictures
		wall_ns:  stream_perf_now() - started
		cpu_ns:   stream_perf_thread_cpu() - cpu_started
	}
}

struct StreamAudioWindow {
	start    int
	end      int
	first_au int
	last_au  int // exclusive
}

// An independent decoder warms up on one overlapping AU, then produces the
// precise intersection of the AAC sample intervals with the video fragment.
fn stream_audio_window(layout StreamLayout, number int) StreamAudioWindow {
	start := number * layout.fragment_frames()
	end := start + layout.fragment_frames()
	first := start / stream_aac_frames
	return StreamAudioWindow{
		start:    start
		end:      end
		first_au: if first > 0 { first - 1 } else { 0 }
		last_au:  (end + stream_aac_frames - 1) / stream_aac_frames
	}
}

fn decode_stream_audio(track media.Track, samples []media.Sample, window StreamAudioWindow,
	epoch &StreamEpoch, generation u64) ![]i16 {
	mut aac := media.new_aac_decoder(track)!
	mut pcm := []i16{cap: (window.end - window.start) * 2}
	mut au := window.first_au
	for sample in samples {
		if sample.track_id != track.id {
			continue
		}
		epoch.check(generation)!
		expected := au * stream_aac_frames
		if au >= window.last_au || sample.dts != expected || sample.pts != expected
			|| sample.duration != stream_aac_frames {
			return error('unexpected loopback AAC timeline')
		}
		frame := aac.decode(sample)!
		if frame.sample_rate != stream_rate || frame.channels != 2
			|| frame.pcm.len != stream_aac_frames * 2 {
			return error('unsupported loopback AAC output format')
		}
		begin := if window.start > expected { window.start - expected } else { 0 }
		end := min_int(stream_aac_frames, window.end - expected)
		if begin < end {
			pcm << frame.pcm[2 * begin..2 * end]
		}
		au++
	}
	if au != window.last_au || pcm.len != (window.end - window.start) * 2 {
		return error('incomplete loopback audio segment')
	}
	return pcm
}

fn stream_parallel_tracks(layout StreamLayout) bool {
	if layout.timescale == 5 {
		return false
	}
	$if stream_perf ? {
		return os.getenv('NICO_STREAM_COMPARE_SERIAL') != '1'
	} $else {
		return true
	}
}

fn decode_stream_segment(init media.InitSegment, data []u8, number int, epoch &StreamEpoch,
	generation u64) !StreamSegment {
	video, audio := init.tracks[0], init.tracks[1]
	layout := stream_layout(video.timescale)!
	window := stream_audio_window(layout, number)
	started := stream_perf_now()
	cpu_started := stream_perf_thread_cpu()
	samples := media.demux_fragment(init, data)!
	parse_ns := stream_perf_now() - started
	if samples.len != stream_picture_count + window.last_au - window.first_au {
		return error('unexpected loopback sample count')
	}
	parallel := stream_parallel_tracks(layout)
	mut video_part := StreamVideoPart{}
	mut pcm := []i16{}
	mut aac_ns := u64(0)
	if parallel {
		// One reserved GOP slot and one demuxed fragment. Join the extra track
		// task even on audio failure, then publish one complete result.
		video_task := spawn decode_stream_video(video, samples, layout, number, epoch, generation)
		audio_started := stream_perf_now()
		pcm = decode_stream_audio(audio, samples, window, epoch, generation) or {
			failure := err
			_ := video_task.wait() or { StreamVideoPart{} }
			return failure
		}
		aac_ns = stream_perf_now() - audio_started
		video_part = video_task.wait()!
	} else {
		video_part = decode_stream_video(video, samples, layout, number, epoch, generation)!
		audio_started := stream_perf_now()
		pcm = decode_stream_audio(audio, samples, window, epoch, generation)!
		aac_ns = stream_perf_now() - audio_started
	}
	$if stream_perf ? {
		ended := stream_perf_now()
		cpu_ns := stream_perf_thread_cpu() - cpu_started +
			if parallel { video_part.cpu_ns } else { 0 }
		heap := gc_heap_usage()
		println('stream perf-decode ${generation} ${number} ${started} ${ended} ${parse_ns} ${video_part.wall_ns} 0 ${aac_ns} ${cpu_ns} ${heap.heap_size} ${heap.free_bytes} ${heap.unmapped_bytes} ${heap.total_bytes}')
	}
	return StreamSegment{
		number:   number
		pictures: video_part.pictures
		pcm:      pcm
	}
}
