module main

fn test_player_demo_decodes_one_gray_frame_and_silence() ! {
	frame, audio := decode_player_demo()!
	assert frame.width == 16 && frame.height == 16
	assert frame.y.len == 256 && frame.y[0] == 16 && frame.y[255] == 235
	assert frame.cb == []u8{len: 64, init: 128}
	assert frame.cr == frame.cb
	assert audio.channels == 1 && audio.sample_rate == 48000
	assert audio.pcm == []i16{len: 1024}
}

fn test_metadata_label_preserves_japanese_codepoints() {
	assert display_line('夜明けのピアノ', 72) == '夜明けのピアノ'
	assert display_line('合成動画', 3) == '合成動…'
	assert display_line('春の街\nを歩く', 20) == '春の街 を歩く'
}

fn test_moving_hls_demos_decode_contiguous_audio_and_varying_frames() ! {
	for rate in [DemoRate.hz44100, .hz48000] {
		clip := decode_demo_clip(rate)!
		expected_rate := if rate == .hz44100 { 44100 } else { 48000 }
		assert clip.sample_rate == expected_rate
		// Three seconds of synthesized PCM plus the first AAC priming frame.
		assert clip.pcm.len == 3 * expected_rate + 1024
		assert clip.pcm.any(it > 2000)
		assert clip.audio_ns == 0
		assert clip.pictures.len == 36
		assert clip.pictures[0].pts_ns == 0
		assert clip.pictures[0].rgba != clip.pictures[12].rgba
		assert clip.duration_ns >= 3 * ns_per_second
		assert clip.duration_ns < 3 * ns_per_second + 24_000_000
		for i in 1 .. clip.pictures.len {
			assert clip.pictures[i - 1].end_ns == clip.pictures[i].pts_ns
		}
		audio_end := clip.audio_ns + presentation_ns(clip.pcm.len, u32(expected_rate))
		end_offset := clip.pictures.last().end_ns - audio_end
		video_tick := presentation_ns(1, 12288)
		assert end_offset > -video_tick && end_offset < video_tick
	}
}

fn test_pts_selects_the_latest_frame_at_or_before_the_clock() {
	// Audio begins at 80 ms; video starts at 100 ms on its 90 kHz clock.
	origin := presentation_ns(3840, 48000)
	pictures := [i64(9000), 12600, 16200].map(DemoPicture{
		pts_ns: presentation_ns(it, 90000) - origin
	})
	assert display_index(pictures, 19_000_000, -1) == -1
	assert display_index(pictures, 20_000_000, -1) == 0
	assert display_index(pictures, 59_999_999, 0) == 0
	assert display_index(pictures, 60_000_000, 0) == 1
	assert display_index(pictures, 105_000_000, 0) == 2
	assert presentation_ns(1024 * 1000, 44100) == 23_219_954_648
}
