module media

fn test_vod_stream_checks_picture_reorder_budget_on_compressed_metadata() ! {
	// The earliest PTS is decoded last. One additional metadata entry would
	// force a thirteenth decoded picture before a single picture could be sent.
	mut samples := []Sample{cap: split_vod_video_budget + 1}
	for i in 0 .. split_vod_video_budget + 1 {
		samples << Sample{
			pts: i64(split_vod_video_budget - i)
		}
	}
	order := vod_sample_order(samples[..split_vod_video_budget], .avc, 0, false)!
	assert order[0].decode_index == split_vod_video_budget - 1
	if _ := vod_sample_order(samples, .avc, 0, false) {
		assert false
	}
}

fn test_vod_stream_requires_whole_aac_at_native_scale() ! {
	assert vod_sample_order([Sample{ timescale: 90000, duration: 1920 }], .aac, 48000, false)!.len == 1
	if _ := vod_sample_order([Sample{ timescale: 90000, duration: 1919 }], .aac, 48000, false) {
		assert false
	}
}

fn test_vod_stream_short_aac_is_only_a_terminal_native_scale_unit() ! {
	short := Sample{
		timescale: 48000
		duration: 16
	}
	whole := Sample{
		timescale: 48000
		duration: 1024
	}
	assert vod_sample_order([whole, short], .aac, 48000, true)!.len == 2
	for samples in [
		[short, whole],
		[Sample{ ...short, timescale: 90000 }],
		[Sample{ ...short, duration: 0 }],
		[Sample{ ...short, duration: 1025 }],
	] {
		if _ := vod_sample_order(samples, .aac, 48000, true) {
			assert false
		}
	}
	if _ := vod_sample_order([whole, short], .aac, 48000, false) {
		assert false
	}
}

fn test_vod_stream_compares_ready_and_missing_heads_in_native_scales() {
	video := VodStreamHead{
		codec: .avc
		time:  VodTime{74, 30}
	}
	audio := VodStreamHead{
		codec: .aac
		time:  VodTime{118400, 48000}
		need:  VodStreamNeed{
			codec: .aac
		}
	}
	assert earlier_vod_head(video, audio).codec == .aac
	next_audio := VodStreamHead{
		...audio
		time: VodTime{118401, 48000}
	}
	assert earlier_vod_head(video, next_audio).codec == .avc
	missing_video := VodStreamHead{
		...video
		need: VodStreamNeed{
			codec: .avc
		}
	}
	ready_audio := VodStreamHead{
		codec: .aac
		time:  audio.time
	}
	assert earlier_vod_head(missing_video, ready_audio).codec == .avc
}
