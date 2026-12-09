module main

import media

fn test_split_vod_source_clock_rejects_fractional_and_unsupported_positions() ! {
	assert split_vod_sample_clock(74, 30)! == 118400
	assert split_vod_sample_clock(73, 25)! == 140160
	for ticks in [i64(-1), 1, split_vod_max_ticks + 1] {
		if _ := split_vod_sample_clock(ticks, 1001) {
			assert false
		}
	}
}

fn test_split_vod_publishes_only_pcm_covered_by_video() ! {
	mut queue := new_stream_audio_queue()
	mut mux := SplitVodMux{
		audio_start: 1024
		audio_end:   1024
		video_end:   1600
	}
	mux.accept_audio(media.VodStreamAudio{
		frame:    media.AudioFrame{
			sample_rate: 48000
			channels:    2
			pcm:         []i16{len: 2048, init: 400}
			pts:         1024
			timescale:   48000
		}
		duration: 1024
	})!
	mux.flush(mut queue, false, false)!
	assert mux.written == 1600
	assert mux.pending.len == 2048
	assert mux.max_pcm == 2048
	assert queue.queued_frames() == 1600
	queue.set_running(true)
	mut buffer := []f32{len: 2048}
	assert queue.fill(buffer.data, 1024, 2) == 1024
	assert buffer.all(it == 0)
	assert queue.fill(buffer.data, 1024, 2) == 0
	assert queue.read_frames() == 1024
	assert buffer.all(it == 0)

	mux.video_end = 3200
	mux.flush(mut queue, false, false)!
	assert mux.written == 2048
	assert mux.pending.len == 0
	assert queue.fill(buffer.data, 1024, 2) == 1024
	assert buffer.all(it == f32(400) / 32768)

	mux.flush(mut queue, false, true)!
	queue.finish_input()
	assert mux.written == 3200
	assert queue.fill(buffer.data, 1024, 2) == 1024
	assert queue.fill(buffer.data, 1024, 2) == 128
	assert queue.read_frames() == 3200
	assert buffer.all(it == 0)
}

fn test_split_vod_accepts_only_flat_fixture_names() ! {
	assert split_vod_resource('audio-1.m4s', '.m4s')! == 'audio-1.m4s'
	for path in ['../audio.m4s', '/audio.m4s', 'https://example.invalid/audio.m4s', 'audio%2f1.m4s'] {
		if _ := split_vod_resource(path, '.m4s') {
			assert false
		}
	}
}

fn test_split_vod_seek_accepts_only_the_verified_first_partial_audio_event() ! {
	sample := i64(169599)
	frame := media.AudioFrame{
		sample_rate: stream_rate
		channels:    2
		pcm:         [i16(5), 7]
		pts:         sample
		timescale:   stream_rate
	}
	mut mux := SplitVodMux{
		audio_end:      sample
		first_seek_pcm: 1
	}
	if _ := mux.accept_audio(media.VodStreamAudio{frame, sample - 1, 1}) {
		assert false
	}
	mux.accept_audio(media.VodStreamAudio{frame, sample, 1})!
	assert mux.audio_end == 169600 && mux.first_seek_pcm == 0
	mut queue := new_stream_audio_queue()
	mux.video_end = 169600
	mux.written = sample
	mux.flush(mut queue, false, false)!
	assert queue.queued_frames() == 1 && mux.pending.len == 0
	if _ := mux.accept_audio(media.VodStreamAudio{media.AudioFrame{ ...frame, pts: 169600 }, 169600, 1}) {
		assert false
	}
}

fn test_split_vod_boundary_plus_one_emits_source_audio_before_first_picture() ! {
	mut queue := new_stream_audio_queue()
	mut mux := SplitVodMux{
		written:        169601
		video_end:      171200
		audio_start:    169601
		audio_end:      169601
		first_seek_pcm: 1023
	}
	first := media.AudioFrame{
		sample_rate: stream_rate
		channels:    2
		pcm:         []i16{len: 2046, init: 17}
		pts:         169601
		timescale:   stream_rate
	}
	mux.accept_audio(media.VodStreamAudio{first, first.pts, 1023})!
	mux.flush(mut queue, false, false)!
	assert mux.written == 170624
	second := media.AudioFrame{
		...first
		pcm: []i16{len: 2048, init: 34}
		pts: 170624
	}
	mux.accept_audio(media.VodStreamAudio{second, second.pts, 1024})!
	mux.flush(mut queue, false, false)!
	assert mux.written == 171200
	assert queue.queued_frames() == 1599
	queue.set_running(true)
	buffer := []f32{len: 3198}
	assert queue.fill(buffer.data, 1599, 2) == 1599
	assert buffer[..2046].all(it == f32(17) / 32768)
	assert buffer[2046..].all(it == f32(34) / 32768)
}
