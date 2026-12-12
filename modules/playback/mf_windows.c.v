module playback

import localvod
import math
import net.urllib
import niconico

#flag windows -DCOBJMACROS
#flag windows -luuid
#flag windows -lmfuuid
#flag windows -ld3d11
#flag windows -ldxguid
#flag windows -lshlwapi
#flag windows -loleaut32
#flag windows -lole32
#flag windows -I @VMODROOT/modules/playback/native
#include "mf_local.h"

@[typedef]
struct C.NicoMf {}

@[typedef]
struct C.NicoMfState {
	position f64
	duration f64
	ready int
	paused int
	seeking int
	seek_pending int
	ended int
	audio int
	video int
	warp int
	error int
	extended int
	width u32
	height u32
}

fn C.nico_mf_open(&u8, u32, &u16, f64, int, &&C.NicoMf, &int) int
fn C.nico_mf_close(&C.NicoMf)
fn C.nico_mf_state(&C.NicoMf, &C.NicoMfState)
fn C.nico_mf_play(&C.NicoMf) int
fn C.nico_mf_pause(&C.NicoMf) int
fn C.nico_mf_seek(&C.NicoMf, f64) int
fn C.nico_mf_volume(&C.NicoMf, f64) int
fn C.nico_mf_rate(&C.NicoMf, f64, &f64) int
fn C.nico_mf_frame(&C.NicoMf, &u8, int, int, &i64) int

@[heap]
struct FoundationSession {
mut:
	native &C.NicoMf = unsafe { nil }
}

fn check_hresult(operation string, code int) ! {
	if code < 0 {
		return error('Media Foundation ${operation} (0x${u32(code):08x})')
	}
}

fn open_foundation(path string, start StartOptions) !Session {
	data := localvod.read_mp4(path)!
	mut session := &FoundationSession{}
	mut step := 0
	hr := C.nico_mf_open(data.data, u32(data.len), unsafe { nil }, start.volume, int(start.paused),
		&session.native, &step)
	check_hresult('を初期化できません [${step}]', hr)!
	return session
}

// The source is issued by the in-process relay. MF never receives the
// upstream address or any account or delivery cookie.
fn open_foundation_relay(relay &niconico.StreamRelay, start StartOptions) !Session {
	source := urllib.parse(relay.url)!
	if !relay.alive() || source.scheme != 'http' || !source.host.starts_with('127.0.0.1:')
		|| relay.url.all_after('://').all_before('/').contains('@') || !source.path.ends_with('/0.m3u8') || source.raw_query != '' {
		return error('ローカル配信中継を確認できませんでした。')
	}
	return open_foundation_url(relay.url, start)
}

// The experimental child receives this capability only from its inherited pipe.
// The catalog process retains the authorized relay and all upstream credentials.
pub fn open_player_relay(url string, start StartOptions) !Session {
	validate_player_relay(url)!
	return open_foundation_url(url, start)
}

fn open_foundation_url(url string, start StartOptions) !Session {
	mut session := &FoundationSession{}
	mut step := 0
	hr := C.nico_mf_open(unsafe { nil }, 0, url.to_wide(), start.volume, int(start.paused),
		&session.native, &step)
	check_hresult('で配信を開けません [${step}]', hr)!
	return session
}

fn (session &FoundationSession) status() Status {
	if session.native == unsafe { nil } {
		return Status{ paused: true }
	}
	mut state := C.NicoMfState{}
	C.nico_mf_state(session.native, &state)
	return Status{
		position: if math.is_finite(state.position) { state.position } else { 0.0 }
		duration: if math.is_finite(state.duration) { state.duration } else { 0.0 }
		ready: state.ready != 0
		paused: state.paused != 0
		seeking: state.seeking != 0
		seek_pending: state.seek_pending != 0
		ended: state.ended != 0
		audio: state.audio != 0
		video: state.video != 0
		warp: state.warp != 0
		width: int(state.width)
		height: int(state.height)
		error_code: state.error
		extended_error: u32(state.extended)
	}
}

fn (mut session FoundationSession) play() ! {
	if session.native == unsafe { nil } { return error('再生を閉じました。') }
	check_hresult('で再生できません', C.nico_mf_play(session.native))!
}

fn (mut session FoundationSession) pause() ! {
	if session.native == unsafe { nil } { return error('再生を閉じました。') }
	check_hresult('で一時停止できません', C.nico_mf_pause(session.native))!
}

fn (mut session FoundationSession) seek(seconds f64) ! {
	if session.native == unsafe { nil } { return error('再生を閉じました。') }
	if !math.is_finite(seconds) || seconds < 0 || seconds > session.status().duration {
		return error('シーク位置が範囲外です。')
	}
	check_hresult('でシークできません', C.nico_mf_seek(session.native, seconds))!
}

fn (mut session FoundationSession) set_volume(level f64) ! {
	if session.native == unsafe { nil } || !math.is_finite(level) || level < 0 || level > 1 {
		return error('音量が範囲外です。')
	}
	check_hresult('で音量を変更できません', C.nico_mf_volume(session.native, level))!
}

fn (mut session FoundationSession) set_rate(rate f64) !f64 {
	if session.native == unsafe { nil } || !math.is_finite(rate) || rate < 0.5 || rate > 2.0 {
		return error('再生速度が範囲外です。')
	}
	mut actual := 0.0
	check_hresult('で再生速度を変更できません', C.nico_mf_rate(session.native, rate, &actual))!
	return actual
}

fn (mut session FoundationSession) frame(mut rgba []u8) !VideoTick {
	if session.native == unsafe { nil } || rgba.len != preview_width * preview_height * 4 {
		return error('描画先が無効です。')
	}
	mut pts := i64(0)
	hr := C.nico_mf_frame(session.native, rgba.data, preview_width, preview_height, &pts)
	check_hresult('で映像を取得できません', hr)!
	return VideoTick{ available: hr == 0, pts: pts }
}

fn (mut session FoundationSession) close() {
	if session.native != unsafe { nil } {
		C.nico_mf_close(session.native)
		session.native = unsafe { nil }
	}
}
