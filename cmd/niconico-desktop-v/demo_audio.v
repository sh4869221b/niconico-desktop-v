module main

$if demo_audio ? {
	import sokol.audio
}

struct DemoAudio {
mut:
	queue  DemoQueue
	buffer int
	active bool
}

fn (mut sink DemoAudio) start(clip DemoClip, position i64, volume int) string {
	$if demo_audio ? {
		if demo_audio_offset(clip, position) >= clip.pcm.len / clip.channels {
			return '音声終了'
		}
		audio.setup(
			sample_rate:   clip.sample_rate
			num_channels:  clip.channels
			buffer_frames: 1024
			packet_frames: 128
			num_packets:   32
		)
		if !audio.is_valid() || audio.sample_rate() != clip.sample_rate
			|| audio.channels() != clip.channels || audio.buffer_frames() <= 0 {
			audio.shutdown()
			return '音声デバイス利用不可'
		}
		sink.buffer = audio.buffer_frames()
		sink.queue = demo_audio_queue(clip, position, sink.buffer)
		sink.active = true
		// Prime the FIFO before anchoring the visual playback clock.
		sink.pump(clip, 0, clip.duration_ns - position, volume)
		return 'PCM出力'
	} $else {
		return 'PCMのみ'
	}
}

fn (mut sink DemoAudio) pump(clip DemoClip, elapsed i64, remaining_ns i64, volume int) {
	$if demo_audio ? {
		if !sink.active {
			return
		}
		due := int(elapsed * clip.sample_rate / ns_per_second)
		want := min_int(sink.queue.total - sink.queue.sent, due + 2 * sink.buffer - sink.queue.sent)
		count := min_int(want, audio.expect())
		if count > 0 {
			samples := sink.queue.samples(clip, count, volume)
			sink.queue.sent += audio.push(samples.data, count)
		}
		tail_ns := 2 * i64(sink.buffer) * ns_per_second / clip.sample_rate
		if sink.queue.sent == sink.queue.total && elapsed >= remaining_ns + tail_ns {
			sink.stop()
		}
	}
}

fn (mut sink DemoAudio) stop() {
	$if demo_audio ? {
		if sink.active {
			audio.shutdown()
			sink.active = false
			sink.queue = DemoQueue{}
		}
	}
}

fn min_int(a int, b int) int {
	return if a < b { a } else { b }
}
