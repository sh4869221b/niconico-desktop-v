module main

import arrays
import sync.stdatomic

$if demo_audio ? {
	import sokol.audio
}

const stream_audio_capacity = (1 + stream_prefetch_slots) * stream_segment_frames

// One UI-thread producer, one output-thread consumer. Storage never resizes.
// Both counters are absolute frame offsets from the start of this generation.
@[heap]
struct StreamAudioQueue {
mut:
	samples  []i16
	written  u64
	read     u64
	running  u64
	volume   u64 = 100
	finished u64
	starved  u64
}

fn new_stream_audio_queue() &StreamAudioQueue {
	return &StreamAudioQueue{
		samples: []i16{len: 2 * stream_audio_capacity}
	}
}

// Copy the selected suffix in full or leave the queue unchanged.
fn (mut queue StreamAudioQueue) enqueue(pcm []i16, skip_frames int) bool {
	if pcm.len % 2 != 0 || skip_frames < 0 || skip_frames > pcm.len / 2
		|| stdatomic.load_u64(&queue.finished) != 0 {
		return false
	}
	frames := pcm.len / 2 - skip_frames
	written := stdatomic.load_u64(&queue.written)
	read := stdatomic.load_u64(&queue.read)
	if u64(frames) > u64(stream_audio_capacity) - (written - read) {
		return false
	}
	start := int(written % u64(stream_audio_capacity))
	first := if frames < stream_audio_capacity - start {
		frames
	} else {
		stream_audio_capacity - start
	}
	arrays.copy(mut queue.samples[2 * start..2 * (start + first)], pcm[2 * skip_frames..2 * (
		skip_frames + first)])
	if first < frames {
		arrays.copy(mut queue.samples[..2 * (frames - first)], pcm[2 * (skip_frames + first)..])
	}
	// The consumer only reads the new data after observing this store.
	stdatomic.store_u64(&queue.written, written + u64(frames))
	return true
}

fn (queue &StreamAudioQueue) read_frames() i64 {
	return i64(stdatomic.load_u64(&queue.read))
}

// Called on the producer thread, where written cannot change between the loads.
fn (queue &StreamAudioQueue) queued_frames() int {
	return int(stdatomic.load_u64(&queue.written) - stdatomic.load_u64(&queue.read))
}

fn (queue &StreamAudioQueue) set_running(running bool) {
	stdatomic.store_u64(&queue.running, u64(running))
}

fn (queue &StreamAudioQueue) set_gain(percent int) {
	gain := if percent < 0 {
		0
	} else if percent > 100 {
		100
	} else {
		percent
	}
	stdatomic.store_u64(&queue.volume, u64(gain))
}

fn (queue &StreamAudioQueue) finish_input() {
	stdatomic.store_u64(&queue.finished, 1)
}

fn (queue &StreamAudioQueue) is_starved() bool {
	return stdatomic.load_u64(&queue.running) != 0 && stdatomic.load_u64(&queue.starved) != 0
}

// The callback performs no allocation and owns the read cursor. Pause takes
// effect at the next callback boundary. A partial final block is zero padded.
fn (queue &StreamAudioQueue) fill(buffer &f32, frames int, channels int) int {
	if frames <= 0 || channels <= 0 {
		return 0
	}
	if channels != 2 || stdatomic.load_u64(&queue.running) == 0 {
		unsafe { vmemset(buffer, 0, frames * channels * int(sizeof(f32))) }
		return 0
	}
	// Observe finished before written, so EOF implies all producer writes are visible.
	eof := stdatomic.load_u64(&queue.finished) != 0
	read := stdatomic.load_u64(&queue.read)
	available := int(stdatomic.load_u64(&queue.written) - read)
	if frames > available && !eof {
		unsafe { vmemset(buffer, 0, frames * 2 * int(sizeof(f32))) }
		stdatomic.store_u64(&queue.starved, 1)
		return 0
	}
	stdatomic.store_u64(&queue.starved, 0)
	count := if available < frames { available } else { frames }
	gain := f32(stdatomic.load_u64(&queue.volume)) / (100 * f32(32768))
	mut source := int(read % u64(stream_audio_capacity)) * 2
	for i in 0 .. count {
		unsafe {
			buffer[2 * i] = f32(queue.samples[source]) * gain
			buffer[2 * i + 1] = f32(queue.samples[source + 1]) * gain
		}
		source += 2
		if source == stream_audio_capacity * 2 {
			source = 0
		}
	}
	if count < frames {
		unsafe { vmemset(buffer + count * 2, 0, (frames - count) * 2 * int(sizeof(f32))) }
	}
	// All reads of these slots finish before the producer can reclaim them.
	stdatomic.store_u64(&queue.read, read + u64(count))
	return count
}

struct StreamAudio {
mut:
	queue &StreamAudioQueue = unsafe { nil }
}

fn (mut sink StreamAudio) start(queue &StreamAudioQueue) bool {
	$if demo_audio ? {
		sink.stop()
		queue.set_running(false)
		sink.queue = queue
		audio.setup(
			sample_rate:        48000
			num_channels:       2
			buffer_frames:      1024
			packet_frames:      128
			num_packets:        32
			stream_userdata_cb: stream_audio_callback
			user_data:          queue
		)
		if !audio.is_valid() || audio.sample_rate() != 48000 || audio.channels() != 2
			|| audio.buffer_frames() <= 0 || audio.buffer_frames() > stream_audio_capacity {
			sink.stop()
			return false
		}
		return true
	} $else {
		return false
	}
}

fn (mut sink StreamAudio) stop() {
	$if demo_audio ? {
		if sink.queue != unsafe { nil } {
			sink.queue.set_running(false)
			// Shutdown joins the callback before releasing the GC root for its userdata.
			audio.shutdown()
			sink.queue = unsafe { nil }
		}
	}
}

$if demo_audio ? {
	$if legacy_sokol_audio_abi ? {
		fn stream_audio_callback(buffer &f32, frames int, channels int, user_data voidptr) {
			fill_stream_audio(buffer, frames, channels, user_data)
		}
	} $else {
		fn stream_audio_callback(buffer &f32, frames i32, channels i32, user_data voidptr) {
			fill_stream_audio(buffer, int(frames), int(channels), user_data)
		}
	}

	fn fill_stream_audio(buffer &f32, frames int, channels int, user_data voidptr) {
		queue := unsafe { &StreamAudioQueue(user_data) }
		queue.fill(buffer, frames, channels)
	}
}
