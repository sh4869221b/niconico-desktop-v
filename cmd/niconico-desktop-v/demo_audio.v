module main

$if demo_audio ? {
	import sokol.audio
}

struct DemoAudio {
mut:
	samples []f32
	cursor  int
	rate    int
	buffer  int
	active  bool
}

fn (mut sink DemoAudio) start(clip DemoClip) string {
	$if demo_audio ? {
		audio.setup(
			sample_rate:   clip.sample_rate
			num_channels:  1
			buffer_frames: 1024
			packet_frames: 128
			num_packets:   32
		)
		if !audio.is_valid() || audio.sample_rate() != clip.sample_rate || audio.channels() != 1
			|| audio.buffer_frames() <= 0 {
			audio.shutdown()
			return '音声デバイス利用不可'
		}
		sink.rate = clip.sample_rate
		sink.buffer = audio.buffer_frames()
		// Preserve a later audio start on the shared timeline with leading silence.
		silence := int((clip.audio_ns * sink.rate + ns_per_second / 2) / ns_per_second)
		frames := silence + clip.pcm.len
		// Sokol reads a whole backend buffer at a time. Pad only the output queue.
		padded := ((frames + sink.buffer - 1) / sink.buffer) * sink.buffer
		sink.samples = []f32{len: padded}
		for i, sample in clip.pcm {
			sink.samples[silence + i] = f32(sample) / 32768.0
		}
		sink.cursor = 0
		sink.active = true
		return '音声出力あり'
	} $else {
		return 'PCMのみ'
	}
}

fn (mut sink DemoAudio) pump(elapsed_ns i64, duration_ns i64) {
	$if demo_audio ? {
		if !sink.active {
			return
		}
		due := int(elapsed_ns * sink.rate / ns_per_second)
		want := min_int(sink.samples.len - sink.cursor, due + 2 * sink.buffer - sink.cursor)
		count := min_int(want, audio.expect())
		if count > 0 {
			sink.cursor += audio.push(&sink.samples[sink.cursor], count)
		}
		tail_ns := 2 * i64(sink.buffer) * ns_per_second / sink.rate
		if sink.cursor == sink.samples.len && elapsed_ns >= duration_ns + tail_ns {
			sink.stop()
		}
	}
}

fn (mut sink DemoAudio) stop() {
	$if demo_audio ? {
		if sink.active {
			audio.shutdown()
			sink.active = false
			sink.samples = []
		}
	}
}

fn min_int(a int, b int) int {
	return if a < b { a } else { b }
}
