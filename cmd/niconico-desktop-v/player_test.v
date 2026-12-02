module main

import danmaku

$if demo_360p ? {
	import crypto.sha256
}

fn test_only_moving_fixture_selections_load_synthetic_comments() {
	for item in [PlayerSelection{ id: 'demo-005' }, PlayerSelection{ id: 'demo-001', fixture: true }] {
		assert synthetic_comments(item)!.len() == 0
	}
	for id in ['demo-005', 'demo-006'] {
		timeline := synthetic_comments(PlayerSelection{ id: id, fixture: true })!
		assert timeline.len() == 60
		mut model := danmaku.new_player(timeline)
		frame := model.seek(800)
		assert frame.active.len == danmaku.max_active_comments
		assert frame.active.filter(it.comment.style.placement == .scrolling).len == 12
		assert frame.active.filter(it.comment.style.placement == .top).len == 4
		assert frame.active.filter(it.comment.style.placement == .bottom).len == 4
		assert model.seek(0).active.len == 0
		after_seek := model.seek(880)
		assert after_seek.active.len == frame.active.len
		for i, entry in after_seek.active {
			assert entry.comment == frame.active[i].comment
			assert entry.age_ms == frame.active[i].age_ms + 80
		}
		prefix := if id == 'demo-005' { '夕景' } else { '朝景' }
		assert frame.active.all(it.comment.text.starts_with(prefix))
		model.set_user_blocked('fixture-A', true)!
		assert model.list_count() == 48
		assert model.seek(800).active.all(it.comment.user_key != 'fixture-A')
	}
}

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
		source_ns := $if demo_360p ? { i64(400_000_000) } $else { 3 * ns_per_second }
		picture_count := $if demo_360p ? { 12 } $else { 36 }
		assert clip.sample_rate == expected_rate
		// The mux retains the first AAC priming frame.
		assert clip.channels == 2
		assert clip.pcm.len == 2 * (source_ns * expected_rate / ns_per_second + 1024)
		mut left_signal, mut right_signal := false, false
		mut stereo_difference := false
		for frame in 0 .. clip.pcm.len / 2 {
			left := clip.pcm[2 * frame]
			right := clip.pcm[2 * frame + 1]
			left_signal = left_signal || left > 2000
			right_signal = right_signal || right > 1000
			stereo_difference = stereo_difference || left != right
		}
		assert left_signal && right_signal && stereo_difference
		assert clip.audio_ns == 0
		assert clip.pictures.len == picture_count
		assert clip.pictures[0].pts_ns == 0
		assert clip.pictures[0].rgba != clip.pictures[picture_count / 3].rgba
		assert clip.duration_ns >= source_ns
		assert clip.duration_ns < source_ns + 24_000_000
		for i in 1 .. clip.pictures.len {
			assert clip.pictures[i - 1].end_ns == clip.pictures[i].pts_ns
		}
		audio_end := clip.audio_ns +
			presentation_ns(clip.pcm.len / clip.channels, u32(expected_rate))
		end_offset := clip.pictures.last().end_ns - audio_end
		$if demo_360p ? {
			assert clip.pictures.last().end_ns == source_ns
			assert end_offset == -presentation_ns(1024, u32(expected_rate))
			for i, picture in clip.pictures {
				assert picture.pts_ns == presentation_ns(i, 30)
			}
			// Reference CABAC planes converted to the player's BT.601 RGBA layout.
			for index, expected in {
				0:  '17dbc3091d15558786d9c16f45e0234ced3a44ecb8630c9ccb2cb714306f9b82'
				4:  '6aa4fda2dc9a14e94a5614c66b6c9809433c265e1e1666de7e6701a9e3cf1633'
				11: 'f5a969c147bb14d0d33936bf3c4209357da0136da8ca56cbb568e8c5046ed98b'
			} {
				assert clip.pictures[index].rgba.len == 640 * 360 * 4
				assert sha256.sum(clip.pictures[index].rgba).hex() == expected
			}
		} $else {
			video_tick := presentation_ns(1, 12288)
			assert end_offset > -video_tick && end_offset < video_tick
		}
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

fn test_playback_clock_pauses_resumes_and_seeks_back() {
	mut clock := DemoClock{}
	clock.move_to(0, true, 1000)
	assert clock.at(1500) == 500
	clock.move_to(clock.at(1500), false, 1500)
	assert clock.at(5000) == 500
	clock.move_to(clock.at(5000), true, 5000)
	assert clock.at(5300) == 800
	clock.move_to(200, false, 5300)
	assert clock.at(8900) == 200
	clock.move_to(0, true, 8900)
	assert clock.at(9000) == 100
}

fn test_pcm_stereo_queue_starts_at_the_new_position_and_pads_its_own_tail() {
	clip := DemoClip{
		pcm:         [i16(4096), -8192, 8192, -4096, 16384, -16384, 4096, 16384]
		channels:    2
		sample_rate: 1000
		audio_ns:    2_000_000
	}
	leading := demo_audio_queue(clip, 0, 4)
	assert leading.samples(clip, 3, 100) == [f32(0), 0, 0, 0, 0.125, -0.25]
	mut started := demo_audio_queue(clip, 3_000_000, 4)
	assert started.first == 1 && started.total == 4
	assert started.samples(clip, 1, 100) == [f32(0.25), -0.125]
	assert started.samples(clip, 1, 50) == [f32(0.125), -0.0625]
	assert started.samples(clip, 1, 0) == [f32(0), 0]
	assert started.samples(clip, 1, 100) == [f32(0.25), -0.125]
	started.sent = 2
	assert started.samples(clip, 2, 100) == [f32(0.125), 0.5, 0, 0]
	// An earlier seek builds a fresh cursor even after the previous queue was advanced.
	restarted := demo_audio_queue(clip, 2_000_000, 4)
	assert restarted.sent == 0
	assert restarted.samples(clip, 1, 100) == [f32(0.125), -0.25]
}
