module main

import danmaku
import media

$if demo_360p ? || demo_native_preview ? || demo_multiref ? || demo_fourref ? || demo_b_preview ?
	|| demo_reference_b ? || demo_earlier_b ? {
	import crypto.sha256
}

$if demo_reference_b ? {
	import encoding.binary
	import math
	import os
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
		picture_count := $if demo_earlier_b ? {
			8
		} $else $if demo_b_preview ? || demo_reference_b ? {
			4
		} $else $if demo_fourref ? {
			96
		} $else $if demo_multiref ? {
			if rate == .hz44100 { 4 } else { 18 }
		} $else $if demo_native_preview ? {
			60
		} $else $if demo_360p ? {
			12
		} $else {
			36
		}
		fps := $if demo_360p ? || demo_native_preview ? || demo_multiref ? || demo_fourref ?
			|| demo_b_preview ? || demo_reference_b ? || demo_earlier_b ? {
			30
		} $else {
			12
		}
		source_ns := presentation_ns(picture_count, u32(fps))
		source_frames := picture_count * expected_rate / fps
		assert clip.sample_rate == expected_rate
		// The mux retains the first AAC priming frame.
		assert clip.channels == 2
		assert clip.pcm.len == 2 * (source_frames + 1024)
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
		$if demo_fourref ? && !demo_b_preview ? && !demo_reference_b ? && !demo_earlier_b ? {
			assert clip.pictures[0].rgba != clip.pictures[4].rgba
			assert clip.pictures[4].rgba == clip.pictures[36].rgba
			assert clip.pictures[4].rgba == clip.pictures[68].rgba
		} $else {
			assert clip.pictures[0].rgba != clip.pictures[picture_count / 3].rgba
		}
		assert clip.duration_ns >= source_ns
		assert clip.duration_ns < source_ns + 24_000_000
		for i in 1 .. clip.pictures.len {
			assert clip.pictures[i - 1].end_ns == clip.pictures[i].pts_ns
		}
		audio_end := clip.audio_ns +
			presentation_ns(clip.pcm.len / clip.channels, u32(expected_rate))
		end_offset := clip.pictures.last().end_ns - audio_end
		$if demo_360p ? || demo_native_preview ? || demo_multiref ? || demo_fourref ?
			|| demo_b_preview ? || demo_reference_b ? || demo_earlier_b ? {
			assert clip.pictures.last().end_ns == source_ns
			$if demo_earlier_b ? {
				// Calculate endpoints independently so fractional 30fps ticks do not add rounding error.
				assert clip.duration_ns == presentation_ns(source_frames + 1024, u32(expected_rate))
			} $else {
				assert end_offset == -presentation_ns(1024, u32(expected_rate))
			}
			for i, picture in clip.pictures {
				assert picture.pts_ns == presentation_ns(i, 30)
			}
			// Reference CABAC planes converted to the player's BT.601 RGBA layout.
			$if demo_multiref ? || demo_native_preview ? || demo_fourref ? || demo_b_preview ?
				|| demo_reference_b ? || demo_earlier_b ? {
				mut rgba := sha256.new()
				for i, picture in clip.pictures {
					assert picture.rgba.len == 640 * 360 * 4
					$if demo_native_preview ? && !demo_multiref ? && !demo_fourref ?
						&& !demo_b_preview ? && !demo_reference_b ? && !demo_earlier_b ? {
						if i > 0 {
							assert picture.rgba != clip.pictures[i - 1].rgba
						}
					}
					rgba.write(picture.rgba)!
				}
				expected := $if demo_earlier_b ? {
					'78d7e8b95a6a00d14f75c8b2fcc0007f61b7d85eeeb304c9890d9d503b0625e2'
				} $else $if demo_reference_b ? {
					'ac1e4a1728c81de48b9b3ba75d42552d6f392227f3d2283b802f7c33e1e88b4e'
				} $else $if demo_b_preview ? {
					if rate == .hz44100 {
						'ece53e68c302f03dc1f463a5674e2a8a6d2c1ab3cf6d6ccb7147b018a7654ac7'
					} else {
						'3f75549106ebbd58abafb03bdf6b062f9029a25737999b7f128c60d93830f131'
					}
				} $else $if demo_fourref ? {
					'85c09ed4a336aba5db88ca843f1d817753910b445bc93013f73fc2493e24d169'
				} $else $if demo_multiref ? {
					if rate == .hz44100 {
						'45e7dd03b294a50794eed9423f59640c909aef154d495a8d2460753846f2e3e2'
					} else {
						'a1c7f134ca44ba9670ebee5de6ccebf56a34b6fecaac7dbbfff64f3609241554'
					}
				} $else {
					'd85b5101e297e78b8ddd0155eda6ee56c2ed4b257ce347afdfa720e6e6f7717b'
				}
				assert rgba.sum([]).hex() == expected
			} $else {
				for index, expected in {
					0:  '17dbc3091d15558786d9c16f45e0234ced3a44ecb8630c9ccb2cb714306f9b82'
					4:  '6aa4fda2dc9a14e94a5614c66b6c9809433c265e1e1666de7e6701a9e3cf1633'
					11: 'f5a969c147bb14d0d33936bf3c4209357da0136da8ca56cbb568e8c5046ed98b'
				} {
					assert clip.pictures[index].rgba.len == 640 * 360 * 4
					assert sha256.sum(clip.pictures[index].rgba).hex() == expected
				}
			}
		} $else {
			video_tick := presentation_ns(1, 12288)
			assert end_offset > -video_tick && end_offset < video_tick
		}
	}
}

$if demo_earlier_b ? {
	fn test_earlier_b_fixture_preserves_two_picture_reorder_and_seeks() ! {
		assets := demo_assets(.hz48000)
		init := media.parse_init(assets.init)!
		video_id := init.tracks[0].id
		video := media.demux_fragment(init, assets.fragments[0])!.filter(it.track_id == video_id)
		assert video.map(it.dts) == [i64(0), 1, 2, 3, 4, 5, 6, 7]
		assert video.map(it.pts) == [i64(0), 4, 2, 1, 3, 7, 5, 6]

		clip := decode_demo_clip(.hz48000)!
		assert display_index(clip.pictures, presentation_ns(4, 30), -1) == 4
		// Decode order is 0, 4, 2, 1...: display the earlier leaf at PTS 1.
		assert display_index(clip.pictures, presentation_ns(1, 30) - 1, -1) == 0
		assert display_index(clip.pictures, presentation_ns(1, 30), -1) == 1
		assert demo_audio_offset(clip, presentation_ns(1, 30) + 1) == 1600
		assert display_index(clip.pictures, clip.duration_ns, -1) == 7
	}
}

$if demo_reference_b ? {
	fn test_reference_b_preserves_original_access_units_and_seeks_to_b_pictures() ! {
		original := [
			'8bb57f4adf95f2f3485dba3794a253d9929685cf568a5df00a5bf0ca2fbae256',
			'bc7d65a62cb7352edbc0aad525e949f1ac579aabe448a7e334ef18e312356f4c',
			'c66d21f1642ab666e89814bd0f06147724d7b5c95944f75df6bd8b12128ae40d',
			'fc5c4341604130b004ed0a21306867ca8e411a0aac1dc0ed2b6543189f8660cd',
		]
		for rate in [DemoRate.hz44100, .hz48000] {
			assets := demo_assets(rate)
			init := media.parse_init(assets.init)!
			assert sha256.sum(init.tracks[0].config).hex() == 'a9bf5f28413f81a02d25aaab5a955174ff0ef836cdbfda44cbc4a6818b832e2e'
			samples := media.demux_fragment(init, assets.fragments[0])!
			video := samples.filter(it.track_id == init.tracks[0].id)
			assert video.map(it.dts) == [i64(0), 1, 2, 3]
			assert video.map(it.pts) == [i64(0), 3, 1, 2]
			for i, sample in video {
				assert sample.timescale == 30 && sample.duration == 1
				assert sample.sync == (i == 0)
				assert sha256.sum(sample.data).hex() == original[i]
			}
			clip := decode_demo_clip(rate)!
			mut clock := DemoClock{}
			clock.move_to(clip.duration_ns, false, 0)
			assert display_index(clip.pictures, clock.at(0), -1) == 3
			for i in [2, 1] {
				at_b := presentation_ns(i, 30)
				clock.move_to(at_b, false, 0)
				assert display_index(clip.pictures, at_b - 1, -1) == i - 1
				picture := display_index(clip.pictures, clock.at(0), -1)
				assert picture == i
				expected := if i == 1 {
					'0acd8df2f285562fd9037686b2837d7a02bc563fc3c08325c275159bc7a3bda9'
				} else {
					'3f7aa8fadbc664f436d575c6b6513bf5dffe7dcaa3866fa39f055d2e61ab9634'
				}
				assert sha256.sum(clip.pictures[picture].rgba).hex() == expected
			}
		}
	}

	fn test_reference_b_virtual_output_has_contiguous_stereo_pcm() ! {
		directory := os.getenv('NICO_REFERENCE_B_PCM_DIR')
		if directory == '' {
			return
		}
		period_bytes := 1024 * 2 * 4
		for rate in [DemoRate.hz44100, .hz48000] {
			clip := decode_demo_clip(rate)!
			captured := os.read_bytes(os.join_path(directory, '${clip.sample_rate}.pcm'))!
			assert captured.len % period_bytes == 0
			expected_size := ((clip.pcm.len * 4 + period_bytes - 1) / period_bytes) * period_bytes
			mut expected := []u8{len: expected_size}
			for i, sample in clip.pcm {
				value := f32(sample) * (f32(75) / (100.0 * 32768.0))
				binary.little_endian_put_u32_at(mut expected, math.f32_bits(value), 4 * i)
			}
			silence := []u8{len: period_bytes}
			mut start := 0
			for start + expected.len <= captured.len
				&& captured[start..start + expected.len] != expected
				&& captured[start..start + period_bytes] == silence {
				start += period_bytes
			}
			assert start + expected.len <= captured.len
			assert captured[start..start + expected.len] == expected
			for offset := start + expected.len; offset < captured.len; offset += period_bytes {
				assert captured[offset..offset + period_bytes] == silence
			}
			println('Virtual PCM ${clip.sample_rate} Hz: ${clip.pcm.len / 2} stereo frames, ${start / period_bytes} leading silent periods, ${(
				captured.len - start - expected.len) / period_bytes} trailing silent periods')
		}
	}
}

$if demo_b_preview ? {
	fn test_b_fixture_keeps_decode_order_and_displays_between_anchors() ! {
		assets := demo_assets(.hz48000)
		init := media.parse_init(assets.init)!
		samples := media.demux_fragment(init, assets.fragments[0])!
		video := samples.filter(it.track_id == init.tracks[0].id)
		assert video.map(it.dts) == [i64(0), 1, 2, 3]
		assert video.map(it.pts) == [i64(0), 2, 1, 3]
		clip := decode_demo_clip(.hz48000)!
		before_b := presentation_ns(1, 30) - 1
		at_b := presentation_ns(1, 30)
		after_b := presentation_ns(2, 30)
		assert display_index(clip.pictures, before_b, -1) == 0
		assert display_index(clip.pictures, after_b, -1) == 2
		// A backward seek restarts selection for the active clip.
		assert display_index(clip.pictures, at_b, -1) == 1
		assert clip.pictures[1].rgba != clip.pictures[0].rgba
		assert clip.pictures[1].rgba != clip.pictures[2].rgba
		assert display_index(clip.pictures, clip.duration_ns, -1) == 3
	}
}

fn test_demo_decode_clock_preserves_extended_ticks_and_rejects_reset() ! {
	mut clock := DemoTrackClock{}
	last_v0 := i64(0xffff_ffff)
	clock.accept(media.Sample{ dts: last_v0, duration: 1 })!
	if _ := clock.accept(media.Sample{ dts: 0, duration: 1 }) {
		assert false, 'a reset to zero is not a timestamp rollover'
	}
	clock.accept(media.Sample{ dts: last_v0 + 1, duration: 1 })!
	start, end := demo_sample_times(media.Sample{ pts: last_v0 + 1, duration: 1, timescale: 30 })!
	assert end > start && start == presentation_ns(last_v0 + 1, 30)
}

fn test_demo_presentation_accepts_signed_offsets_and_rejects_ambiguous_intervals() ! {
	start, end := demo_sample_times(media.Sample{ pts: -1, duration: 1, timescale: 30 })!
	assert start == -33_333_333 && end == 0
	for invalid in [media.Sample{ pts: demo_max_tick, duration: 1, timescale: 30 },
		media.Sample{ pts: demo_clock_seconds, duration: 1, timescale: 1 },
		media.Sample{ pts: 0, duration: 1, timescale: 0 }, media.Sample{
			pts:       0
			duration:  1
			timescale: 4_000_000_000
		}] {
		if _, _ := demo_sample_times(invalid) {
			assert false, 'accepted invalid sample interval ${invalid}'
		}
	}
	mut pictures := [DemoPicture{ pts_ns: 0, end_ns: 1 }, DemoPicture{ pts_ns: 2, end_ns: 3 },
		DemoPicture{ pts_ns: 1, end_ns: 2 }]
	order_demo_pictures(mut pictures)!
	assert pictures.map(it.pts_ns) == [i64(0), 1, 2]
	pictures[2].pts_ns = 1
	if _ := order_demo_pictures(mut pictures) {
		assert false, 'accepted duplicate presentation timestamps'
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

// Seed a dirty buffer to model buffers reused by the native backend.
fn fake_audio_pull(mut stream DemoPcmStream, frames int) ([]f32, bool) {
	mut buffer := []f32{len: frames * 2, init: 123.0}
	ack := stream.fill(buffer.data, frames, 2)
	return buffer, ack
}

fn test_pcm_preroll_preserves_offset_and_clears_reused_buffers() {
	clip := DemoClip{
		pcm:         [i16(4096), -8192, 8192, -4096, 16384, -16384]
		channels:    2
		sample_rate: 1000
		audio_ns:    2_000_000
	}
	mut stream := new_demo_pcm_stream(clip, 0, 100)
	too_early, early_ack := fake_audio_pull(mut stream, 3)
	assert too_early == []f32{len: 6} && !early_ack
	assert stream.next_frame == -2
	stream.activate()
	mut wrong_format := [f32(123)]
	assert !stream.fill(wrong_format.data, 1, 1)
	assert wrong_format == [f32(0)] && stream.next_frame == -2
	mixed, mixed_ack := fake_audio_pull(mut stream, 3)
	assert mixed == [f32(0), 0, 0, 0, 0.125, -0.25] && !mixed_ack
	tail, tail_ack := fake_audio_pull(mut stream, 3)
	assert tail == [f32(0.25), -0.125, 0.5, -0.5, 0, 0] && !tail_ack
	assert !stream.can_close(1_000_000_000, 10_000_000)
	after_eof, eof_ack := fake_audio_pull(mut stream, 1)
	assert after_eof == [f32(0), 0] && eof_ack
	stream.acknowledge_eof(20_000_000)
	assert !stream.can_close(19_999_999, 10_000_000)
	assert !stream.can_close(29_999_999, 10_000_000)
	assert stream.can_close(30_000_000, 10_000_000)
	repeated, repeated_ack := fake_audio_pull(mut stream, 2)
	assert repeated == []f32{len: 4} && !repeated_ack
}

fn test_fake_sink_keeps_stereo_sequence_during_render_stalls() {
	clip := DemoClip{
		pcm:         []i16{len: 8192 * 2, init: i16((index * 7) % 32000 + 1)}
		channels:    2
		sample_rate: 48000
	}
	for stall_ms in [30, 45, 69] {
		mut clock := DemoClock{}
		clock.move_to(0, true, 100_000_000)
		mut stream := new_demo_pcm_stream(clip, 0, 75)
		stream.activate()
		mut index := 0
		// Only the device runs during the simulated GUI stall.
		for presentation_ns(index, 48000) < i64(stall_ms) * 1_000_000 {
			block, ack := fake_audio_pull(mut stream, 1024)
			assert !ack
			for sample, value in block {
				assert value == f32(clip.pcm[index * 2 + sample]) * (f32(0.75) / 32768.0)
			}
			index += 1024
		}
		assert stream.next_frame == index
		assert clock.at(100_000_000 + i64(stall_ms) * 1_000_000) == i64(stall_ms) * 1_000_000
	}
}

fn test_pcm_seek_and_gain_generations_have_independent_cursors_and_eof() {
	clip := DemoClip{
		pcm:         [i16(4096), -8192, 8192, -4096, 16384, -16384]
		channels:    2
		sample_rate: 1000
	}
	mut old := new_demo_pcm_stream(clip, 0, 100)
	old.activate()
	initial, _ := fake_audio_pull(mut old, 1)
	assert initial == [f32(0.125), -0.25]
	mut resumed := new_demo_pcm_stream(clip, 2_000_000, 50)
	resumed.activate()
	after_seek, _ := fake_audio_pull(mut resumed, 1)
	assert after_seek == [f32(0.25), -0.25]
	assert old.next_frame == 1
	_, eof_ack := fake_audio_pull(mut resumed, 1)
	assert eof_ack
	resumed.acknowledge_eof(10)
	assert resumed.can_close(20, 10) && !old.can_close(20, 10)
	// Pausing/muting stops that generation; reopening uses the supplied media position.
	mut unmuted := new_demo_pcm_stream(clip, 1_000_000, 75)
	unmuted.activate()
	reopened, _ := fake_audio_pull(mut unmuted, 1)
	assert reopened == [f32(0.1875), -0.09375]
	assert !unmuted.can_close(20, 10)
}

fn pcm_generation_from_temporary_clip() &DemoPcmStream {
	return new_demo_pcm_stream(DemoClip{
		pcm:         [i16(4096), -8192]
		channels:    2
		sample_rate: 48000
	}, 0, 100)
}

fn test_active_generation_retains_pcm_across_collection() {
	mut stream := pcm_generation_from_temporary_clip()
	stream.activate()
	gc_collect()
	output, ack := fake_audio_pull(mut stream, 1)
	assert output == [f32(0.125), -0.25] && !ack
}

fn test_sokol_callback_overwrites_device_buffer_without_opening_device() {
	$if demo_audio ? {
		clip := DemoClip{
			pcm:         [i16(4096), -8192]
			channels:    2
			sample_rate: 1000
		}
		stream := new_demo_pcm_stream(clip, 0, 100)
		mut output := [f32(1), 1, 1, 1]
		demo_audio_callback(output.data, 2, 2, stream)
		assert output == [f32(0), 0, 0, 0]
		stream.activate()
		demo_audio_callback(output.data, 2, 2, stream)
		assert output == [f32(0.125), -0.25, 0, 0]
		assert !stream.can_close(max_u64, 1)
		demo_audio_callback(output.data, 2, 2, stream)
		assert output == [f32(0), 0, 0, 0]
		assert stream.can_close(max_u64, 1)
	}
}
