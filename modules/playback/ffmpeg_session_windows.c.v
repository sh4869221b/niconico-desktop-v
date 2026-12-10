module playback

import math

#flag windows -lwinmm
#flag windows -I @VMODROOT/modules/playback/native
#include "ffmpeg_audio.h"

@[typedef]
struct C.NicoFfmpegAudio {}
fn C.nico_audio_open(&int) &C.NicoFfmpegAudio
fn C.nico_audio_pause(&C.NicoFfmpegAudio, int) int
fn C.nico_audio_reset(&C.NicoFfmpegAudio) int
fn C.nico_audio_push(&C.NicoFfmpegAudio, &u8, int, int) int
fn C.nico_audio_position(&C.NicoFfmpegAudio) i64
fn C.nico_audio_end(&C.NicoFfmpegAudio)

const ffmpeg_video_queue = 32
const ffmpeg_event_queue = 8

@[heap]
struct FFmpegSession {
	url string
	path string
	gpu ?FFmpegGPUProbe
mut:
	device &C.NicoFfmpegAudio = unsafe { nil }
	job ?&FFmpegJob
	inbox chan FFmpegStreamEvent
	done chan bool
	video []FFmpegSample
	pending FFmpegStreamEvent
	submitted i64
	audio_floor i64
	target i64
	duration i64
	last_video i64
	ready bool
	presented bool
	paused bool
	seeking bool = true
	eos bool
	ended bool
	failure string
	volume int = 75
}

// This factory is used by the watch player after authenticated IPC supplies a
// local relay created by its parent specifically for the FFmpeg backend.
pub fn open_ffmpeg_player_relay(url string, path string, seconds f64, paused bool) !Session {
	return open_ffmpeg_chosen_relay(url, path, seconds, paused, none)
}

pub fn open_ffmpeg_gpu_probe_relay(url string, path string, seconds f64, paused bool,
	choice FFmpegGPUProbe) !Session {
	$if watch_ui_probe && mf_ui_probe ? {
		return open_ffmpeg_chosen_relay(url, path, seconds, paused, choice)
	}
	return error('D3D11VA requires the isolated GUI probe build.')
}

fn open_ffmpeg_chosen_relay(url string, path string, seconds f64, paused bool,
	gpu ?FFmpegGPUProbe) !Session {
	validate_player_relay(url)!
	if !math.is_finite(seconds) || seconds < 0 || seconds * 1000 > f64(ffmpeg_live_seek_limit_ms) {
		return error('FFmpeg 試験版の再開位置は先頭180秒までです。')
	}
	// The worker validates the installed pair before the device is opened.
	mut session := &FFmpegSession{url: url, path: path, paused: paused, gpu: gpu}
	session.start(i64(math.round(seconds * 1000)))
	return session
}

fn (mut session FFmpegSession) cancel() {
	if mut job := session.job {
		job.cancel()
		_ := <-session.done
		session.job = none
	}
}

fn (mut session FFmpegSession) start(target i64) {
	session.cancel()
	session.inbox = chan FFmpegStreamEvent{cap: ffmpeg_event_queue}
	session.done = chan bool{cap: 1}
	session.video = []FFmpegSample{cap: ffmpeg_video_queue}
	session.pending = FFmpegStreamEvent{}
	session.target = target
	session.submitted = 0
	session.audio_floor = 0
	session.last_video = target
	session.ready = false
	session.presented = false
	session.seeking = true
	session.eos = false
	session.ended = false
	session.failure = ''
	job := &FFmpegJob{}
	session.job = job
	spawn ffmpeg_live_worker(job, session.url, session.path, target, session.gpu, session.inbox, session.done)
}

fn (session &FFmpegSession) played() i64 {
	if session.device == unsafe { nil } { return 0 }
	position := C.nico_audio_position(session.device)
	if position < 0 { return -1 }
	return if position < session.submitted { position } else { session.submitted }
}

fn (session &FFmpegSession) status() Status {
	played := session.played()
	return Status{
		position: f64(session.target) / 1000 + f64(if played < 0 { 0 } else { played }) / 48000
		duration: f64(session.duration) / 1000
		ready: session.ready
		paused: session.paused
		seeking: session.seeking
		ended: session.ended
		audio: session.device != unsafe { nil }
		gpu_probe_readback: session.gpu != none && session.presented
		gpu_probe_requested: session.gpu != none
		video: true
		width: preview_width
		height: preview_height
		failure: session.failure
	}
}

fn (mut session FFmpegSession) play() ! {
	if session.device != unsafe { nil } && C.nico_audio_pause(session.device, 0) != 1 {
		return error('FFmpeg の音声出力を開始できません。')
	}
	session.paused = false
}

fn (mut session FFmpegSession) pause() ! {
	if session.device != unsafe { nil } && C.nico_audio_pause(session.device, 1) != 1 {
		return error('FFmpeg の音声出力を停止できません。')
	}
	session.paused = true
}

fn (mut session FFmpegSession) set_volume(level f64) ! {
	if !math.is_finite(level) || level < 0 || level > 1 { return error('音量が範囲外です。') }
	session.volume = int(math.round(level * 100))
}

fn (mut session FFmpegSession) seek(seconds f64) ! {
	if !math.is_finite(seconds) || seconds < 0 || seconds >= f64(session.duration) / 1000 {
		return error('FFmpeg のシーク位置が範囲外です。')
	}
	if seconds * 1000 > f64(ffmpeg_live_seek_limit_ms) {
		return error('FFmpeg 試験版のシークは先頭180秒までです。')
	}
	if session.device != unsafe { nil } && C.nico_audio_reset(session.device) != 1 {
		return error('FFmpeg の音声出力をリセットできません。')
	}
	session.start(i64(math.round(seconds * 1000)))
}

fn (mut session FFmpegSession) submit(data &u8, frames int) !bool {
	result := C.nico_audio_push(session.device, data, frames, session.volume)
	if result < 0 { return error('FFmpeg の PCM を音声デバイスに送れません。') }
	if result == 0 { return false }
	session.submitted += frames
	return true
}

fn (mut session FFmpegSession) pad_to(target i64) !bool {
	for session.submitted < target {
		gap := target - session.submitted
		if gap > 96_000 { return error('FFmpeg の音声時刻が不連続です。') }
		frames := int(if gap > 1024 { 1024 } else { gap })
		if !session.submit(unsafe { nil }, frames)! { return false }
	}
	return true
}

fn (mut session FFmpegSession) event(event FFmpegStreamEvent) !bool {
	if event.failure != '' { return error(event.failure) }
	if event.finished { session.eos = true; return true }
	if event.duration_ms > 0 {
		session.duration = event.duration_ms
		session.audio_floor = (event.sample.ms - session.target) * 48
		if session.device == unsafe { nil } {
			mut reason := 0
			session.device = C.nico_audio_open(&reason)
			if session.device == unsafe { nil } {
				return error('FFmpeg の実音声デバイスを開けません（WaveOut ${reason}）。')
			}
		}
		return true
	}
	sample := event.sample
	if sample.ms < session.target - 1 { return error('FFmpeg の旧時刻の出力を拒否しました。') }
	if sample.lane == 1 {
		if session.video.len >= ffmpeg_video_queue { return false }
		session.video << sample
		session.last_video = sample.ms
		return true
	}
	expected := (sample.ms - session.target) * 48
	if expected - session.submitted > 48 && !session.pad_to(expected)! { return false }
	if session.submitted - expected > 72 { return error('FFmpeg の音声が重複しています。') }
	return session.submit(sample.data.data, sample.data.len / 4)
}

fn (mut session FFmpegSession) frame(mut rgba []u8) !VideoTick {
	return session.advance(mut rgba) or {
		session.failure = err.msg()
		session.seeking = false
		session.cancel()
		return VideoTick{}
	}
}

fn (mut session FFmpegSession) advance(mut rgba []u8) !VideoTick {
	if session.failure != '' || session.ended { return VideoTick{} }
	if rgba.len != ffmpeg_picture_size { return error('FFmpeg の描画先が無効です。') }
	if session.device != unsafe { nil } && session.submitted < session.audio_floor {
		session.pad_to(session.audio_floor)!
	}
	for _ in 0 .. 48 {
		if session.pending.sample.lane != 0 {
			if !session.event(session.pending)! { break }
			session.pending = FFmpegStreamEvent{}
		}
		select {
			event := <-session.inbox {
				if !session.event(event)! {
					session.pending = event
					break
				}
			}
			else { break }
		}
	}
	if !session.ready && session.video.len > 0 && session.submitted > 0 {
		session.ready = true
		session.seeking = false
		if !session.paused { session.play()! }
	}
	if !session.ready {
		if session.eos { return error('FFmpeg の提示を開始できません。') }
		return VideoTick{}
	}
	played := session.played()
	if played < 0 { return error('FFmpeg の音声デバイス時刻を取得できません。') }
	clock := session.target + played / 48
	if session.eos && session.last_video > session.target + session.submitted / 48 {
		session.pad_to((session.last_video - session.target + 1) * 48)!
	}
	if session.eos && played >= session.submitted && session.video.len == 0 {
		session.ended = true
		return VideoTick{}
	}
	mut present := -1
	for i, picture in session.video {
		if picture.ms <= clock { present = i } else { break }
	}
	// A paused seek displays its first available picture without starting audio.
	if present < 0 && session.paused && !session.presented && session.video.len > 0 && played == 0 { present = 0 }
	if present < 0 { return VideoTick{} }
	picture := session.video[present]
	for i := 0; i < rgba.len; i += 4 {
		rgba[i] = picture.data[i + 2]
		rgba[i + 1] = picture.data[i + 1]
		rgba[i + 2] = picture.data[i]
		rgba[i + 3] = 255
	}
	session.video.delete_many(0, present + 1)
	session.presented = true
	return VideoTick{available: true, pts: picture.ms * 10000}
}

fn (mut session FFmpegSession) close() {
	session.cancel()
	C.nico_audio_end(session.device)
	session.device = unsafe { nil }
}
