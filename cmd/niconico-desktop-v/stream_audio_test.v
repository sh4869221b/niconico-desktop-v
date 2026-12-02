module main

import time

fn stream_pull(queue &StreamAudioQueue, frames int, channels int) ([]f32, int) {
	mut output := []f32{len: frames * channels, init: -99}
	count := queue.fill(output.data, frames, channels)
	return output, count
}

fn test_stream_queue_pauses_and_waits_for_a_complete_device_block() {
	mut queue := new_stream_audio_queue()
	assert queue.enqueue([i16(1024), -2048], 0)
	assert queue.queued_frames() == 1
	paused, paused_count := stream_pull(queue, 2, 2)
	assert paused == [f32(0), 0, 0, 0]
	assert paused_count == 0
	assert !queue.is_starved()
	queue.set_running(true)
	starved, starved_count := stream_pull(queue, 2, 2)
	assert starved == paused
	assert starved_count == 0
	assert queue.is_starved()
	assert queue.read_frames() == 0
	assert queue.queued_frames() == 1
	queue.set_running(false)
	assert !queue.is_starved()
	queue.set_running(true)
	mut next := [i16(-3072), 4096]
	assert queue.enqueue(next, 0)
	next[0] = 32767
	wrong_channels, wrong_count := stream_pull(queue, 2, 1)
	assert wrong_count == 0 && wrong_channels == [f32(0), 0]
	first, first_count := stream_pull(queue, 2, 2)
	assert first_count == 2
	assert first == [f32(1.0 / 32), -1.0 / 16, -3.0 / 32, 1.0 / 8]
	assert !queue.is_starved()
	assert queue.read_frames() == 2 && queue.queued_frames() == 0
}

fn test_stream_queue_eof_skip_and_gain() {
	mut queue := new_stream_audio_queue()
	pcm := [i16(-1), -1, 4096, -8192, -16384, 8192, 16384, -4096]
	assert !queue.enqueue(pcm[..7], 0)
	assert !queue.enqueue(pcm, -1)
	assert !queue.enqueue(pcm, 5)
	assert queue.enqueue(pcm, 4)
	assert queue.queued_frames() == 0
	assert queue.enqueue(pcm, 1)
	queue.set_running(true)
	queue.set_gain(-10)
	silence, muted_count := stream_pull(queue, 1, 2)
	assert silence == [f32(0), 0] && muted_count == 1
	queue.set_gain(50)
	half, half_count := stream_pull(queue, 1, 2)
	assert half == [f32(-0.25), 0.125] && half_count == 1
	queue.finish_input()
	assert !queue.enqueue(pcm, 0)
	queue.set_gain(150)
	last, last_count := stream_pull(queue, 3, 2)
	assert last == [f32(0.5), -0.125, 0, 0, 0, 0] && last_count == 1
	assert !queue.is_starved()
	assert queue.read_frames() == 3
	empty, empty_count := stream_pull(queue, 1, 2)
	assert empty_count == 0 && empty == [f32(0), 0]
	assert !queue.is_starved()
	assert queue.read_frames() == 3 && queue.queued_frames() == 0
}

fn test_stream_queue_wraps_with_both_stereo_channels_and_enforces_capacity() {
	mut queue := new_stream_audio_queue()
	fill := []i16{len: 2 * stream_audio_capacity + 2, init: 8192}
	assert !queue.enqueue(fill, 0)
	// Leave one unused slot at the end so the next write splits at the boundary.
	assert queue.enqueue(fill, 2)
	queue.set_running(true)
	mut discard := []f32{len: 2 * (stream_audio_capacity - 2)}
	assert queue.fill(discard.data, stream_audio_capacity - 2, 2) == stream_audio_capacity - 2
	assert queue.queued_frames() == 1
	assert !queue.enqueue(fill, 1)
	assert queue.enqueue([i16(-8192), 4096, 8192, -16384], 0)
	result, count := stream_pull(queue, 3, 2)
	assert count == 3 && result == [f32(0.25), 0.25, -0.25, 0.125, 0.25, -0.5]
	assert queue.read_frames() == stream_audio_capacity + 1
	assert queue.enqueue(fill, 1)
	assert queue.queued_frames() == stream_audio_capacity
	assert !queue.enqueue([i16(0), 0], 0)
}

// Exercise the actual SPSC publication/reclamation order across two wraps,
// with mismatched producer/consumer block sizes and a partial final callback.
fn stream_check_consumer(queue &StreamAudioQueue, total int) bool {
	mut output := []f32{len: 2 * 513}
	mut cursor := 0
	deadline := time.sys_mono_now() + 10_000_000_000
	for cursor < total && time.sys_mono_now() < deadline {
		count := queue.fill(output.data, 513, 2)
		if count == 0 {
			time.sleep(time.millisecond)
			continue
		}
		for i in 0 .. count {
			want := f32((cursor + i) % 16000 + 1) / 32768
			if output[2 * i] != want || output[2 * i + 1] != -want {
				return false
			}
		}
		cursor += count
	}
	return cursor == total
}

fn test_stream_queue_concurrent_publication_and_reuse() {
	total := 2 * stream_audio_capacity + 123
	mut queue := new_stream_audio_queue()
	queue.set_running(true)
	reader := spawn stream_check_consumer(queue, total)
	mut chunk := []i16{len: 4096 * 2}
	deadline := time.sys_mono_now() + 10_000_000_000
	for start := 0; start < total; start += 4096 {
		count := if total - start < 4096 { total - start } else { 4096 }
		for i in 0 .. count {
			value := i16((start + i) % 16000 + 1)
			chunk[2 * i] = value
			chunk[2 * i + 1] = -value
		}
		for !queue.enqueue(chunk[..2 * count], 0) {
			assert time.sys_mono_now() < deadline
			time.sleep(time.millisecond)
		}
	}
	queue.finish_input()
	assert reader.wait()
	assert queue.read_frames() == total && queue.queued_frames() == 0
}
