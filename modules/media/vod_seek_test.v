module media

import os

fn test_vod_seek_rounds_up_to_first_whole_pcm_sample_without_overflow() ! {
	assert vod_seek_audio_tick(VodTime{341247, 96000}, 48000)! == 170624
	assert vod_seek_audio_tick(VodTime{99, 30}, 48000)! == 158400
	assert vod_seek_audio_tick(VodTime{max_timestamp, 48000}, 48000)! == max_timestamp
	if _ := vod_seek_audio_tick(VodTime{max_timestamp, 1}, 48000) {
		assert false
	}
}

fn test_vod_seek_aac_warmup_tail_ignores_the_previous_window_shape() {
	for sequence in [AacWindowSequence.only_long, .long_start, .eight_short, .long_stop] {
		mut spectrum := AacSpectrum{
			sequence: sequence
			kbd:      true
		}
		for i in 0 .. aac_short_windows {
			spectrum.bins[i * aac_short_samples] = f64(i + 1) * 20
		}
		sine := aac_windowed_imdct(spectrum, false)
		kbd := aac_windowed_imdct(spectrum, true)
		assert sine[..aac_frame_samples] != kbd[..aac_frame_samples]
		assert sine[aac_frame_samples..].any(it != 0.0)
		assert sine[aac_frame_samples..] == kbd[aac_frame_samples..]
	}
}

fn test_vod_seek_candidate_does_not_advance_the_validated_cursor() ! {
	playlist := Playlist{
		segments: [Segment{ uri: 'first.m4s' }, Segment{ uri: 'second.m4s' }]
	}
	root := os.join_path(@VMODROOT, 'cmd', 'niconico-desktop-v', 'fixtures')
	video_path := os.join_path(root, 'earlier-b', '48000', 'init.mp4')
	audio_path := os.join_path(root, '48000', 'init.mp4')
	video_tracks := parse_init(os.read_bytes(video_path)!)!.tracks
	audio_tracks := parse_init(os.read_bytes(audio_path)!)!.tracks
	video := SplitVodRendition{
		playlist: playlist
		init:     InitSegment{
			tracks: video_tracks.filter(it.codec == .avc)
		}
	}
	audio := SplitVodRendition{
		playlist: playlist
		init:     InitSegment{
			tracks: audio_tracks.filter(it.codec == .aac)
		}
	}
	mut stream := new_split_vod_seek(video, audio, VodSeekPoint{
		target:        VodTime{98, 30}
		video_segment: 1
		generation:    4
	})!
	assert stream.video.index == 0 && stream.audio.index == 0
	request := stream.pull(0)!
	if request is VodStreamNeed {
		assert request.segment.uri == 'second.m4s' && request.generation == 4
		mut rejected := false
		stream.supply(request, []u8{}) or { rejected = true }
		assert rejected
		assert stream.video.index == 0 && stream.audio.index == 0
		retry := stream.pull(0)!
		assert retry is VodStreamNeed && retry == request
	} else {
		assert false
	}
}
