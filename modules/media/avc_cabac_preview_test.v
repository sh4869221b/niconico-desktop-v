module media

import crypto.sha256
import os

fn test_native_cabac_preview_matches_display_and_reference_planes() ! {
	check_native_cabac_preview('native-preview', '48000', 60, 60, 1, false,
		'e783b73cd276f0fe41f4b31992d73551f0f7dd69b6cb2d78934fbc2b073e30d2',
		'f5da80af946f06387e77cf92edaa4bda6c6cc98b8d8a064153c9048216c8690b')!
}

fn test_native_multiref_mux_matches_display_and_reference_planes() ! {
	check_native_cabac_preview('multiref', '44100', 4, 4, 2, true,
		'd02fa65c712b6982175a9d7d45e618136e3d198286b745e2509a26061df059f3',
		'2c8f08245331ff3cb35af0fdf0575b38ba75a5103c74798d7f680146ba5e577c')!
	check_native_cabac_preview('multiref', '48000', 18, 18, 2, false,
		'6e591901ce2e312b1dbb20ebda22e13b149a1ed6dd818c03f74b9f2d5def2d2e',
		'8a4f80281aaf1d536f796e01f1468762490a78c5cc8a0a13344f5772e51bb2e3')!
}

fn test_native_fourref_mux_matches_display_and_reference_planes_across_idrs() ! {
	check_native_cabac_preview('fourref', '48000', 96, 32, 4, false,
		'0cbdc7f09bfff5842c51b6851602a976766db822931fc7a1dd96fb7281c8bb61',
		'8ddcb591a8438813c4de990a0d9fc353e05714c62011053a8607331ae3df7b31')!
}

fn check_native_cabac_preview(fixture string, rate string, count int, gop int, refs u32, weighted bool, visible_sha string, coded_sha string) ! {
	dir := os.join_path(@VMODROOT, 'cmd', 'niconico-desktop-v', 'fixtures', fixture, rate)
	init := parse_init(os.read_bytes(os.join_path(dir, 'init.mp4'))!)!
	assert init.tracks.len == 2 && init.tracks[0].codec == .avc && init.tracks[1].codec == .aac
	fragment := os.read_bytes(os.join_path(dir, 'seg0.m4s'))!
	track := init.tracks[0]
	samples := demux_fragment(init, fragment)!.filter(it.track_id == track.id)
	assert samples.len == count
	mut decoder := new_avc_decoder(track)!
	assert decoder.sps.max_refs == refs
	assert decoder.sps.poc_bits == 0 && decoder.pps.weighted_pred == weighted
	mut visible := sha256.new()
	mut coded := sha256.new()
	for index, sample in samples {
		in_gop := index % gop
		assert sample.sync == (in_gop == 0)
		assert sample.pts == index && sample.dts == index
		assert sample.timescale == 30 && sample.duration == 1
		frame := decoder.decode(sample)!
		assert frame.width == 640 && frame.height == 360
		assert frame.pts == sample.pts && frame.timescale == sample.timescale
		visible.write(frame.y)!
		visible.write(frame.cb)!
		visible.write(frame.cr)!
		reference := decoder.reference or { return error('missing coded preview reference') }
		assert reference.count == if in_gop + 1 < int(refs) {
			in_gop + 1
		} else {
			int(refs)
		}
		for slot in 0 .. reference.count {
			assert reference.frames[slot].pts == samples[index - slot].pts
		}
		retained := reference.frames[0]
		assert retained.width == 640 && retained.height == 368
		coded.write(retained.y)!
		coded.write(retained.cb)!
		coded.write(retained.cr)!
	}
	assert visible.sum([]).hex() == visible_sha
	assert coded.sum([]).hex() == coded_sha
}
