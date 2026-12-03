module main

import encoding.binary
import media
import sync.stdatomic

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

struct StreamIndex {
	count int
	init  media.InitSegment
}

fn (index StreamIndex) duration() i64 {
	return index.count * stream_segment_ns
}

fn (index StreamIndex) segment_at(position i64) int {
	return min_int(index.count - 1, int(position / stream_segment_ns))
}

fn stream_segment_count(data string) !int {
	playlist := media.parse_playlist(data)!
	if playlist.kind != .media || !playlist.end_list || playlist.segments.len == 0
		|| playlist.segments.len > stream_max_segments {
		return error('unsupported loopback playlist')
	}
	for i, segment in playlist.segments {
		if segment.sequence != u64(i) || segment.init_uri != 'init.mp4'
			|| segment.uri != 'seg${i}.m4s' || segment.duration != 1.6 || segment.discontinuity {
			return error('unsupported loopback segment index')
		}
	}
	return playlist.segments.len
}

fn stream_init(data []u8) !media.InitSegment {
	init := media.parse_init(data)!
	if init.tracks.len != 2 || init.tracks[0].codec != .avc || init.tracks[0].timescale != 5
		|| init.tracks[1].codec != .aac || init.tracks[1].timescale != stream_rate
		|| init.tracks[0].config.len < 5 || init.tracks[0].config[4] & 3 != 3 {
		return error('unsupported loopback initialization')
	}
	return init
}

struct StreamSegment {
	number   int
	pictures []DemoPicture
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

fn decode_stream_segment(init media.InitSegment, data []u8, number int, epoch &StreamEpoch,
	generation u64) !StreamSegment {
	video, audio := init.tracks[0], init.tracks[1]
	aac_count := stream_segment_frames / stream_aac_frames
	preroll := if number == 0 { 0 } else { 1 }
	started := stream_perf_now()
	cpu_started := stream_perf_thread_cpu()
	samples := media.demux_fragment(init, data)!
	parse_ns := stream_perf_now() - started
	mut avc_ns := u64(0)
	mut rgba_ns := u64(0)
	mut aac_ns := u64(0)
	if samples.len != stream_picture_count + aac_count + preroll {
		return error('unexpected loopback sample count')
	}
	mut avc := media.new_avc_decoder(video)!
	mut aac := media.new_aac_decoder(audio)!
	mut pictures := []DemoPicture{cap: stream_picture_count}
	mut pcm := []i16{cap: stream_segment_frames * 2}
	mut audio_index := 0
	for sample in samples {
		epoch.check(generation)!
		if sample.track_id == video.id {
			if pictures.len >= stream_picture_count || sample.duration != 2
				|| sample.dts != i64(number * 8 + pictures.len * 2)
				|| (pictures.len == 0 && !stream_starts_at_idr(sample)) {
				return error('loopback video requires an independent GOP and continuous DTS')
			}
			start, end := demo_sample_times(sample)!
			decode_started := stream_perf_now()
			frame := avc.decode(sample)!
			avc_ns += stream_perf_now() - decode_started
			if frame.width != stream_width || frame.height != stream_height {
				return error('unsupported loopback picture dimensions')
			}
			rgba_started := stream_perf_now()
			rgba := demo_rgba(frame)
			rgba_ns += stream_perf_now() - rgba_started
			pictures << DemoPicture{
				pts_ns: start
				end_ns: end
				rgba:   rgba
			}
		} else {
			expected := i64(number * stream_segment_frames +
				(audio_index - preroll) * stream_aac_frames)
			if sample.track_id != audio.id || audio_index >= aac_count + preroll
				|| sample.dts != expected || sample.pts != expected
				|| sample.duration != stream_aac_frames {
				return error('unexpected loopback AAC timeline')
			}
			decode_started := stream_perf_now()
			frame := aac.decode(sample)!
			aac_ns += stream_perf_now() - decode_started
			if frame.sample_rate != stream_rate || frame.channels != 2
				|| frame.pcm.len != stream_aac_frames * 2 {
				return error('unsupported loopback AAC output format')
			}
			if audio_index >= preroll {
				pcm << frame.pcm
			}
			audio_index++
		}
	}
	if pictures.len != stream_picture_count || pcm.len != stream_segment_frames * 2 {
		return error('incomplete loopback presentation segment')
	}
	order_demo_pictures(mut pictures)!
	picture_ns := stream_segment_ns / stream_picture_count
	for i, picture in pictures {
		if picture.pts_ns != number * stream_segment_ns + i * picture_ns
			|| picture.end_ns != picture.pts_ns + picture_ns {
			return error('noncontiguous loopback presentation timestamps')
		}
	}
	$if stream_perf ? {
		ended := stream_perf_now()
		cpu_ns := stream_perf_thread_cpu() - cpu_started
		heap := gc_heap_usage()
		println('stream perf-decode ${generation} ${number} ${started} ${ended} ${parse_ns} ${avc_ns} ${rgba_ns} ${aac_ns} ${cpu_ns} ${heap.heap_size} ${heap.free_bytes} ${heap.unmapped_bytes} ${heap.total_bytes}')
	}
	return StreamSegment{
		number:   number
		pictures: pictures
		pcm:      pcm
	}
}
