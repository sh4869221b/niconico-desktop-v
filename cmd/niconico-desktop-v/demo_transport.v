module main

struct DemoClock {
mut:
	position_ns i64
	anchor_ns   i64
	running     bool
}

fn (clock DemoClock) at(now_ns i64) i64 {
	return if clock.running {
		clock.position_ns + now_ns - clock.anchor_ns
	} else {
		clock.position_ns
	}
}

fn (mut clock DemoClock) move_to(position_ns i64, running bool, now_ns i64) {
	clock.position_ns = position_ns
	clock.running = running
	clock.anchor_ns = now_ns
}

// Audio cursors are frames, including for interleaved stereo.
struct DemoQueue {
	first int
	total int
mut:
	sent int
}

fn demo_audio_offset(clip DemoClip, position i64) int {
	scaled := (position - clip.audio_ns) * clip.sample_rate
	// At a position earlier than the audio track, emit leading silence.
	return if scaled < 0 {
		int((scaled - ns_per_second + 1) / ns_per_second)
	} else {
		int(scaled / ns_per_second)
	}
}

fn demo_audio_queue(clip DemoClip, position i64, buffer int) DemoQueue {
	first := demo_audio_offset(clip, position)
	remaining := clip.pcm.len / clip.channels - first
	return DemoQueue{
		first: first
		total: if remaining > 0 { ((remaining + buffer - 1) / buffer) * buffer } else { 0 }
	}
}

fn (queue DemoQueue) samples(clip DemoClip, count int, volume int) []f32 {
	mut result := []f32{len: count * clip.channels}
	gain := f32(volume) / (100.0 * 32768.0)
	for i in 0 .. count {
		source := (queue.first + queue.sent + i) * clip.channels
		if source >= 0 && source + clip.channels <= clip.pcm.len {
			for channel in 0 .. clip.channels {
				result[i * clip.channels + channel] = f32(clip.pcm[source + channel]) * gain
			}
		}
	}
	return result
}
