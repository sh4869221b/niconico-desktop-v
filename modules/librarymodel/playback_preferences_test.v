module librarymodel

import os
import rand

fn test_explicit_playback_choice_can_be_reopened_and_reselected() {
	dir := os.join_path(os.temp_dir(), 'nico-pref-' + rand.uuid_v4())
	defer { os.rmdir_all(dir) or {} }
	store := open_store(dir)!
	assert store.playback_preferences()! == PlaybackPreferences{}
	selected := PlaybackPreferences{ffmpeg: true, ffmpeg_path: os.join_path(dir, 'ffmpeg.exe')}
	store.save_playback_preferences(selected)!
	assert open_store(dir)!.playback_preferences()! == selected
	mut refused := false
	store.save_playback_preferences(PlaybackPreferences{ffmpeg: true, ffmpeg_path: 'ffmpeg.exe'}) or {
		refused = true
	}
	assert refused
	assert store.playback_preferences()! == selected
	reset := PlaybackPreferences{ffmpeg_path: selected.ffmpeg_path}
	store.save_playback_preferences(reset)!
	assert open_store(dir)!.playback_preferences()! == reset
}

fn test_gpu_choice_and_legacy_cpu_preferences_round_trip() {
	dir := os.join_path(os.temp_dir(), 'nico-gpu-pref-' + rand.uuid_v4())
	defer { os.rmdir_all(dir) or {} }
	store := open_store(dir)!
	os.write_file(os.join_path(dir, 'playback.json'), '{"ffmpeg":true,"ffmpeg_path":"${os.join_path(dir, 'ffmpeg.exe').replace('\\', '\\\\')}"}')!
	legacy := store.playback_preferences()!
	assert legacy.ffmpeg && legacy.ffmpeg_gpu_adapter == ''
	gpu := PlaybackPreferences{...legacy, ffmpeg_gpu_adapter: '0/8086:46d4'}
	store.save_playback_preferences(gpu)!
	assert open_store(dir)!.playback_preferences()! == gpu
	store.save_playback_preferences(legacy)!
	assert open_store(dir)!.playback_preferences()! == legacy
	store.save_playback_preferences(PlaybackPreferences{})!
	assert open_store(dir)!.playback_preferences()! == PlaybackPreferences{}
}
