module main

$if local_vod_ci ? {
	import crypto.sha256
	import media
	import os
	import sync.stdatomic
	import time

	// Read through the same worker and consume its bounded presentation and
	// audio queues without needing an audio device or an interactive desktop.
	fn check_local_vod(path string, pcm_path string, options media.AvcDecoderOptions) ! {
		mut trace := os.create(pcm_path + '.trace')!
		defer { trace.close() }
		mut pcm := os.create(pcm_path)!
		defer { pcm.close() }
		mut playback := new_split_playback(0, 1, false, none, path, options)
		playback.queue.set_gain(75)
		playback.queue.set_running(true)
		job := spawn split_vod_worker(mut playback)
		defer {
			stdatomic.store_u64(&playback.epoch.value, 0)
			job.wait()
		}
		mut rgba := []u8{len: stream_width * stream_height * 4, init: 255}
		mut block := []f32{len: 2 * stream_aac_frames}
		deadline := time.sys_mono_now() + u64(45 * time.second)
		for time.sys_mono_now() < deadline {
			state := playback.snapshot()
			if state.failure != '' {
				return error(state.failure)
			}
			playback.lock.lock()
			next := if playback.pictures.len > 0 { playback.pictures[0].at } else { i64(-1) }
			playback.lock.unlock()
			if next >= 0 {
				if picture := playback.take(next) {
					fill_demo_rgba(picture.frame, mut rgba)
					trace.writeln('local frame ${picture.at} ${picture.end} ${sha256.sum(rgba).hex()}')!
					playback.release()
				}
			}
			ready := playback.queue.queued_frames()
			if ready > 0 {
				n := playback.queue.fill(block.data, min_int(ready, stream_aac_frames), 2)
				bytes := unsafe { (&u8(block.data)).vbytes(2 * n * int(sizeof(f32))) }
				if pcm.write(bytes)! != bytes.len {
					return error('short diagnostic PCM write')
				}
			} else if state.finished && next < 0 {
				trace.writeln('local complete ${playback.queue.read_frames()}')!
				return
			} else if next < 0 {
				time.sleep(time.millisecond)
			}
		}
		return error('local playback check timed out')
	}
}
