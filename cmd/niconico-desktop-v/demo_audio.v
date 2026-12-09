module main

$if demo_audio ? {
	import sokol.audio
	import time
}

struct DemoAudio {
mut:
	stream   &DemoPcmStream = unsafe { nil }
	drain_ns u64
}

fn (mut sink DemoAudio) start(clip DemoClip, position i64, volume int) string {
	$if demo_audio ? {
		if demo_audio_offset(clip, position) >= clip.pcm.len / clip.channels {
			return '音声終了'
		}
		// The backend may call into the generation before setup returns.
		sink.stream = new_demo_pcm_stream(clip, position, volume)
		audio.setup(
			sample_rate:        clip.sample_rate
			num_channels:       clip.channels
			buffer_frames:      1024
			packet_frames:      128
			num_packets:        32
			stream_userdata_cb: demo_audio_callback
			user_data:          sink.stream
		)
		if !audio.is_valid() || audio.sample_rate() != clip.sample_rate
			|| audio.channels() != clip.channels || audio.buffer_frames() <= 0 {
			sink.stop()
			return '音声デバイス利用不可'
		}
		// Allow the backend buffer to drain after it requests the first block past EOF.
		sink.drain_ns = u64(presentation_ns(2 * i64(audio.buffer_frames()), u32(clip.sample_rate)))
		// An unvalidated device can request silence, but must not consume media.
		sink.stream.activate()
		return 'PCM出力'
	} $else {
		return 'PCMのみ'
	}
}

fn (mut sink DemoAudio) finish(now u64) {
	$if demo_audio ? {
		if sink.stream != unsafe { nil } && sink.stream.can_close(now, sink.drain_ns) {
			sink.stop()
		}
	}
}

fn (mut sink DemoAudio) stop() {
	$if demo_audio ? {
		if sink.stream != unsafe { nil } {
			// Shutdown joins the backend before we release the clip PCM and cursor.
			audio.shutdown()
			sink.stream = unsafe { nil }
		}
	}
}

$if demo_audio ? {
	$if legacy_sokol_audio_abi ? {
		fn demo_audio_callback(buffer &f32, frames int, channels int, user_data voidptr) {
			fill_demo_audio(buffer, frames, channels, user_data)
		}
	} $else {
		fn demo_audio_callback(buffer &f32, frames i32, channels i32, user_data voidptr) {
			fill_demo_audio(buffer, int(frames), int(channels), user_data)
		}
	}

	fn fill_demo_audio(buffer &f32, frames int, channels int, user_data voidptr) {
		mut stream := unsafe { &DemoPcmStream(user_data) }
		if stream.fill(buffer, frames, channels) {
			stream.acknowledge_eof(time.sys_mono_now())
		}
	}
}

fn min_int(a int, b int) int {
	return if a < b { a } else { b }
}
