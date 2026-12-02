module media

import crypto.sha256
import os

fn test_native_cabac_preview_matches_display_and_reference_planes() ! {
	dir := os.join_path(@VMODROOT, 'cmd', 'niconico-desktop-v', 'fixtures', 'native-preview',
		'48000')
	init := parse_init(os.read_bytes(os.join_path(dir, 'init.mp4'))!)!
	assert init.tracks.len == 2 && init.tracks[0].codec == .avc && init.tracks[1].codec == .aac
	fragment := os.read_bytes(os.join_path(dir, 'seg0.m4s'))!
	track := init.tracks[0]
	samples := demux_fragment(init, fragment)!.filter(it.track_id == track.id)
	assert samples.len == 60
	mut decoder := new_avc_decoder(track)!
	mut visible := sha256.new()
	mut coded := sha256.new()
	for index, sample in samples {
		assert sample.sync == (index == 0)
		assert sample.pts == index && sample.dts == index
		assert sample.timescale == 30 && sample.duration == 1
		frame := decoder.decode(sample)!
		assert frame.width == 640 && frame.height == 360
		assert frame.pts == sample.pts && frame.timescale == sample.timescale
		visible.write(frame.y)!
		visible.write(frame.cb)!
		visible.write(frame.cr)!
		reference := decoder.reference or { return error('missing coded preview reference') }
		assert reference.frame.width == 640 && reference.frame.height == 368
		coded.write(reference.frame.y)!
		coded.write(reference.frame.cb)!
		coded.write(reference.frame.cr)!
	}
	assert visible.sum([]).hex() == 'e783b73cd276f0fe41f4b31992d73551f0f7dd69b6cb2d78934fbc2b073e30d2'
	assert coded.sum([]).hex() == 'f5da80af946f06387e77cf92edaa4bda6c6cc98b8d8a064153c9048216c8690b'
}
