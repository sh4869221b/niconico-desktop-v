module media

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
