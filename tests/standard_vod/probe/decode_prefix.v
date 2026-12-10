module main

import media
import strconv
import time

// Only the diagnostic recording limits grow for a 24-second probe.
const max_soak_video_pictures = 24 * 30
const max_soak_audio_units = 1200

// Time AVC decoding alone over the prefix already accepted by the stream
// probe. Reading, demux, PCM, and writing frame digests are outside the clock.
fn run_decode_prefix(root string, count_arg string, profile ProbeVideo) ! {
	count := strconv.atoi(count_arg)!
	check(count > 0 && count <= max_soak_video_pictures, 'invalid decode timing prefix')!
	master := read_playlist(root, 'master.m3u8')!
	selection := media.select_split_vod(master, 0, 'audio_1')!
	mut video := open_lane_for_mode(root, selection.video_uri, .avc, true)!
	mut decoder := media.new_avc_decoder_with_options(video.track()!, profile.avc)!
	limit := if profile.large_hd_fragments { 512 * 1024 } else { max_segment_bytes }
	mut elapsed := i64(0)
	mut decoded := 0
	for decoded < count {
		segment := video.next_segment() or { return error('decode timing prefix ended early') }
		data := read_resource(root, segment.uri, '.m4s', limit)!
		samples := video.demux_next(data)!
		for sample in samples {
			check(sample.data.len <= max_segment_bytes, 'decode timing AU exceeds stream limit')!
			sw := time.new_stopwatch()
			frame := decoder.decode(sample)!
			elapsed += sw.elapsed().nanoseconds()
			check(frame.width == profile.width && frame.height == profile.height,
				'decode timing returned unexpected geometry')!
			decoded++
			if decoded == count {
				break
			}
		}
	}
	println('decoded=${decoded} avc_ns=${elapsed}')
}
