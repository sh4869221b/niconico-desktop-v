module main

import crypto.sha256
import niconico
import os
import playback
import time

fn await_window(mut player playback.FFmpegPlayback, generation u64) !playback.FFmpegWindow {
	end := time.sys_mono_now() + u64(30 * time.second)
	for time.sys_mono_now() < end {
		window := player.poll(generation)!
		if window.generation != 0 { return window }
		time.sleep(5 * time.millisecond)
	}
	return error('fixture window timed out')
}

fn show(label string, window playback.FFmpegWindow) ! {
	println('${label} span ${window.target_us} ${window.end_us} ${window.duration_us}')
	for frame in window.video {
		println('${label} video ${frame.pts_us} ${sha256.sum(window.bytes(frame)!).hex()}')
	}
	// Reduce ordinary synthetic PCM to timing and a transient aggregate.
	mut hash := sha256.new()
	mut first := i64(-1)
	mut samples := 0
	for chunk in window.audio {
		bytes := window.bytes(chunk)!
		hash.write(bytes)!
		samples += bytes.len / 4
		if first < 0 {
			for n := 0; n < bytes.len; n += 4 {
				sample := i16(u16(bytes[n]) | (u16(bytes[n + 1]) << 8))
				if sample > 300 || sample < -300 {
					first = chunk.pts_us + i64(n / 4) * 1_000_000 / 48000
					break
				}
			}
		}
	}
	if window.audio.len > 0 {
		println('${label} audio ${window.audio[0].pts_us} ${samples} ${first} ${hash.sum([]u8{}).hex()}')
	}
}

fn exercise() ! {
	if os.args.len !in [3, 4] { return error('usage: probe FFMPEG FIXTURE_PORT [cancel]') }
	tools := playback.installed_ffmpeg(os.args[1])!
	if os.args[2] == 'check' { return }
	_, watch := niconico.watch_probe_clients(os.args[2].int())!
	mut low := watch.ffmpeg_relay(watch.authorize('sm987650001', '', .economy)!)!
	defer { low.stop() }
	if os.args.len == 4 {
		if os.args[3] != 'cancel' { return error('unsupported fixture mode') }
		mut guarded := playback.new_ffmpeg_playback(tools, low)!
		generation := guarded.request_window(0)!
		time.sleep(600 * time.millisecond)
		start := time.sys_mono_now()
		guarded.close()
		assert guarded.poll(generation)!.generation == 0
		println('closed ${(time.sys_mono_now() - start) / 1_000_000}')
		return
	}
	mut high := watch.ffmpeg_relay(watch.authorize('sm987650001', '', .high)!)!
	defer { high.stop() }
	mut player := playback.new_ffmpeg_playback(tools, low)!
	defer { player.close() }
	player.set_paused(false)!
	initial := player.request_window(0)!
	first := await_window(mut player, initial)!
	assert !player.is_paused()
	show('initial', first)!
	mut next := first.end_us
	for next < first.duration_us {
		generation := player.request_window(next)!
		chunk := await_window(mut player, generation)!
		assert chunk.target_us == next && chunk.end_us > next && chunk.duration_us == first.duration_us
		show('linear', chunk)!
		next = chunk.end_us
	}
	assert next == first.duration_us
	player.set_paused(true)!
	obsolete := player.request_window(500_000)!
	gen := player.request_window(1_980_000)!
	assert player.poll(obsolete)!.generation == 0
	seeked := await_window(mut player, gen)!
	assert seeked.target_us == 1_980_000 && player.is_paused()
	show('seek', seeked)!
	transferred := player.change_quality(high, seeked.target_us)!
	switched := await_window(mut player, transferred)!
	assert switched.target_us == seeked.target_us && player.is_paused()
	show('quality', switched)!
	player.set_paused(false)!
	last := player.request_window(switched.duration_us - 350_000)!
	tail := await_window(mut player, last)!
	assert tail.end_us == tail.duration_us && !player.is_paused()
	show('tail', tail)!
	pending := player.request_window(0)!
	time.sleep(100 * time.millisecond)
	player.close()
	assert player.poll(pending)!.generation == 0
	println('closed')
}

fn main() {
	exercise() or {
		eprintln(err.msg())
		exit(1)
	}
}
