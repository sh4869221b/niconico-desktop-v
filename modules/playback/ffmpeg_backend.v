module playback

import niconico

struct FFmpegResult {
	window  FFmpegWindow
	failure string
}

// A single-owner pull interface for the experimental presenter. Presentation
// and audio-device clocks belong to the caller. Relay lifetimes belong to the
// watch controller that obtained them.
pub struct FFmpegPlayback {
	tools FFmpegTools
mut:
	relay      &niconico.StreamRelay
	job        ?&FFmpegJob
	generation u64
	closed     bool
	paused     bool = true
}

pub fn new_ffmpeg_playback(tools FFmpegTools, relay &niconico.StreamRelay) !FFmpegPlayback {
	ffmpeg_relay_url(relay)!
	if tools.ffmpeg == '' || tools.ffprobe == '' {
		return error('インストール済みの ffmpeg と ffprobe を選択してください。')
	}
	return FFmpegPlayback{ tools: tools, relay: relay }
}

fn ffmpeg_relay_url(relay &niconico.StreamRelay) !string {
	if relay == unsafe { nil } {
		return error('FFmpeg 用のローカル配信中継がありません。')
	}
	url := relay.ffmpeg_input()!
	validate_player_relay(url)!
	return url
}

pub fn (player &FFmpegPlayback) is_paused() bool {
	return player.paused
}

pub fn (mut player FFmpegPlayback) set_paused(paused bool) ! {
	if player.closed { return error('FFmpeg の再生を閉じました。') }
	player.paused = paused
}

fn (mut player FFmpegPlayback) cancel() {
	if mut job := player.job {
		job.cancel()
		_ := <-job.done
		player.job = none
	}
}

pub fn (mut player FFmpegPlayback) request_window(target_us i64) !u64 {
	return player.change_quality(player.relay, target_us)
}

// A quality change uses the caller's position on the common video timeline.
// The paused flag is retained. Starting any request invalidates prior results.
pub fn (mut player FFmpegPlayback) change_quality(relay &niconico.StreamRelay, target_us i64) !u64 {
	if player.closed || target_us < 0 || target_us > ffmpeg_max_duration {
		return error('FFmpeg の再生要求が無効です。')
	}
	url := ffmpeg_relay_url(relay)!
	player.cancel()
	player.relay = relay
	player.generation++
	job := &FFmpegJob{}
	player.job = job
	spawn ffmpeg_worker(job, player.tools, url, player.generation, target_us)
	return player.generation
}

pub fn (mut player FFmpegPlayback) poll(generation u64) !FFmpegWindow {
	if player.closed || generation != player.generation { return FFmpegWindow{} }
	if running := player.job {
		select {
			result := <-running.done {
				player.job = none
				if result.failure != '' { return error(result.failure) }
				return result.window
			}
			else {
			}
		}
	}
	return FFmpegWindow{}
}

pub fn (mut player FFmpegPlayback) close() {
	player.cancel()
	player.closed = true
}

fn ffmpeg_worker(job &FFmpegJob, tools FFmpegTools, url string, generation u64, target_us i64) {
	window := read_ffmpeg_window(job, tools, url, generation, target_us) or {
		job.done <- FFmpegResult{ failure: err.msg() }
		return
	}
	job.done <- FFmpegResult{ window: window }
}
