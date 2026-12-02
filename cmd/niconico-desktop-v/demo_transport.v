module main

import sync.stdatomic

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

// A generation borrows immutable clip PCM. Only the audio callback advances its cursor.
@[heap]
struct DemoPcmStream {
	pcm      []i16
	channels int
	gain     f32
mut:
	next_frame   int
	eof_reported bool
	eof_ns       u64
	enabled      u64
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

fn new_demo_pcm_stream(clip DemoClip, position i64, volume int) &DemoPcmStream {
	return &DemoPcmStream{
		pcm:        clip.pcm
		channels:   clip.channels
		gain:       f32(volume) / (100.0 * 32768.0)
		next_frame: demo_audio_offset(clip, position)
	}
}

fn (stream &DemoPcmStream) activate() {
	stdatomic.store_u64(&stream.enabled, 1)
}

fn (mut stream DemoPcmStream) fill(buffer &f32, frames int, channels int) bool {
	if frames <= 0 || channels <= 0 {
		return false
	}
	if channels != stream.channels || stdatomic.load_u64(&stream.enabled) == 0 {
		unsafe { vmemset(buffer, 0, frames * channels * int(sizeof(f32))) }
		return false
	}
	limit := stream.pcm.len / channels
	at_eof := stream.next_frame >= limit
	for i in 0 .. frames {
		source := stream.next_frame
		for channel in 0 .. channels {
			unsafe {
				buffer[i * channels + channel] = if source >= 0 && source < limit {
					f32(stream.pcm[source * channels + channel]) * stream.gain
				} else {
					f32(0)
				}
			}
		}
		if source < limit {
			stream.next_frame++
		}
	}
	// A later callback has moved past the buffer containing the last PCM.
	if at_eof && !stream.eof_reported {
		stream.eof_reported = true
		return true
	}
	return false
}

fn (stream &DemoPcmStream) acknowledge_eof(now u64) {
	stdatomic.store_u64(&stream.eof_ns, now)
}

fn (stream &DemoPcmStream) can_close(now u64, drain_ns u64) bool {
	eof := stdatomic.load_u64(&stream.eof_ns)
	return eof != 0 && now >= eof && now - eof >= drain_ns
}
