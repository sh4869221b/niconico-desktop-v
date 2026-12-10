module librarymodel

import crypto.rand
import json2
import os

const playback_file = 'playback.json'

pub struct PlaybackPreferences {
pub:
	ffmpeg bool
	ffmpeg_path string
	ffmpeg_gpu_adapter string
}

pub fn (p PlaybackPreferences) name() string {
	return if p.ffmpeg && p.ffmpeg_gpu_adapter != '' {
		'FFmpeg（D3D11VA・CPU 読み戻し）'
	} else if p.ffmpeg { 'FFmpeg（ソフトウェア復号・試験版）' } else { 'Media Foundation' }
}

fn (p PlaybackPreferences) valid() bool {
	return p.ffmpeg_path.len <= 4096 && !p.ffmpeg_path.contains_any('\x00\r\n')
		&& (!p.ffmpeg || os.is_abs_path(p.ffmpeg_path))
		&& (p.ffmpeg_gpu_adapter == '' || (p.ffmpeg && p.ffmpeg_gpu_adapter.len <= 12
			&& !p.ffmpeg_gpu_adapter.contains_any('\x00\r\n')))
}

pub fn (store Store) playback_preferences() !PlaybackPreferences {
	guard := store.acquire_lock()!
	defer { guard.release() }
	path := os.join_path(store.directory, playback_file)
	info := os.lstat(path) or {
		if absent_file_error(err) { return PlaybackPreferences{} }
		return LibraryError{kind: .io}
	}
	if info.get_filetype() != .regular || info.size > 8192 { return LibraryError{kind: .corrupt} }
	data := os.read_file(path) or { return LibraryError{kind: .io} }
	if data.len > 8192 { return LibraryError{kind: .corrupt} }
	p := json2.decode[PlaybackPreferences](data, strict: true) or { return LibraryError{kind: .corrupt} }
	if !p.valid() { return LibraryError{kind: .corrupt} }
	return p
}

pub fn (store Store) save_playback_preferences(p PlaybackPreferences) ! {
	if !p.valid() { return LibraryError{kind: .invalid_input} }
	guard := store.acquire_lock()!
	defer { guard.release() }
	suffix := rand.bytes(12) or { return LibraryError{kind: .io} }
	temp := os.join_path(store.directory, '.playback-${suffix.hex()}.tmp')
	data := json2.encode(p)
	if data.len > 8192 { return LibraryError{kind: .limit_exceeded} }
	write_temporary(temp, data)!
	defer { os.rm(temp) or {} }
	replace_file(temp, os.join_path(store.directory, playback_file))!
}
