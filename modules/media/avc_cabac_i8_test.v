module media

import crypto.sha256
import encoding.binary
import encoding.hex
import os

// Native r3108 VCL NAL units from testdata/avc_cabac_i8/generate.py.
const avc_i8_mixed_config = '0164000affe100166764000aacb44b42000003000200000300141e244d4001000668ee04cb22c0fdf8f800'
const avc_i8_mixed_nals = [
	'00000368658884cc4f52d440e47a716f00f84a79f1ce2d2ce8261ef4f68a13ecd019ba2af8563e7c0647ca5ff61e38480b06c95aa3aaed902a45d15ffd555167c0fa1f6323f7a71ad8ee63c3e0d9791506aa41beae9bebd1c2b56676593c4f9abaaea7030e3e6644da0ca4f63badcfbfdfc6850aa81db63b68dbd32ab86a45af69b945f9d8ad19ba425bc37e61979b1012c8d1a77c8cf5ec4d9b156916b35576cbeb044b495f82812a3fc012b14571a2e1a81f536c447be94335c8650b6a2a0320aafead22d607593cc3ff448154a6f1338dac5687ce8b10ac18b12e96160e5c09b0c3303e48df45b0e48759474f4c4dce2548c346f0ca5d7ec2392dabecb35812dfbc6fa9b580c7e73afb1c90838044e8dc45a78ae0e71ffa2d4023c8190cebdd017bd90c8b86d42ca73aca19d11ae145fa5e52eb6bd887a4cc6650ab1f0944ef6f2232c17fbbffb22a088ef85dc1858e56fe4e146397b1846c588eaada333ccd24f60b2d04b97ae1b40e0d5c6ecd1bd39f8ec9081ad960c29f7ed72302d54ff851007466eb7fa859676619f94ef15295fa9af5107b3a866e73a908598d0495e50bace6bdc99bffb085e682d582ce813d5b6f35266f32b1153ae29fd7a3f07681c49d4c5720a37969581cfc952afe9d8de647f28cafac30caba3af7565677bd07d50d0f2507269fc5b13e8507cbdf77352d2045fde3a31cca9237bad41c442d3869270fdb784040c5a7d5f57e0ab1f8b420e6ac1ed929f3c5d05b07f32110e19e5ee1660863372bd5cabc2c0f5045784cc32e59b1a64a26811d52ff6bbdf56478a04c9262fa73cde22a5be8c161794d99c7604e406331c3fe9f085b20d15752bc4c38c955a9852bcc9fcfb7187c36eb7f3a9ad570ca5a9495958017d5081a4236cf67fc028bf8dee086e2f07f35b794580c3fe2389c8a322a1d876b3dcb24e7e33a025af1c304c2e40982b3dd16d4a6b42ddc182fd08fe55ca4244e3e66d830bad895b5d6776062ce7fd64c04eb666087fa2b5a2cfa573ce002558ef4966261ede8849686301905efc4cccd2d7ae9298dd6f01ccda2110755347e332213045064cf6aca1205e7979d4d4caa265f79dac9fb36117844efb8f611ffd0c53b87ac306361f966215dc00d6722492602ded542eb45d0fd99e3874d011bb0bac9dcde258ad3903d6fefb1c1e685c18183e75b2dad44071e737f501cd28d330997e0b6d132dbf3aedaf36ec9013dcf',
	'0000000a419a23989fc6857793cf',
	'0000000a419a43989fc6857793cf',
	'00000007419a63989f15d0',
	'0000000a419a83989fc6857793cf',
]!

fn test_cabac_intra8_mixed_native_reference() ! {
	track := Track{
		config:    hex.decode(avc_i8_mixed_config)!
		id:        1
		timescale: 1200000
		codec:     .avc
	}
	mut decoder := new_avc_decoder(track)!
	mut pixels := []u8{cap: 7680}
	mut samples := []Sample{cap: avc_i8_mixed_nals.len}
	for index, payload in avc_i8_mixed_nals {
		sample := Sample{
			data:      hex.decode(payload)!
			track_id:  track.id
			pts:       i64(index) * 240000
			timescale: track.timescale
			sync:      index == 0
		}
		samples << sample
		if index < 2 {
			mut half := sample.data[..sample.data.len / 2 + 1].clone()
			binary.big_endian_put_u32(mut half, u32(half.len - 4))
			if _ := decoder.decode(Sample{ ...sample, data: half }) {
				assert false, 'accepted a truncated Intra_8x8 reference chain'
			}
		}
		frame := decoder.decode(sample)!
		assert frame.width == 32 && frame.height == 32 && frame.pts == sample.pts
		pixels << frame.y
		pixels << frame.cb
		pixels << frame.cr
	}
	assert avc_i8_idr_counts(decoder, samples[0])! == [3, 1, 0]!
	assert sha256.sum(pixels).hex() == 'a621182f881e726a9438fccee3d4ded9c78e6cce85cce21f312eb19c4b0c12a2'
	assert pixels[..1536] != pixels[1536..3072]
	assert pixels[3072..4608] == pixels[4608..6144]
	assert pixels[4608..6144] != pixels[6144..]
	dir := os.getenv('NICO_AVC_CABAC_I8_TESTDATA')
	if dir != '' {
		data := os.read_bytes(os.join_path(dir, 'mixed_i8_32x32.mp4'))!
		moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
		assert moofs.len == samples.len
		init := parse_init(data[..moofs[0].start])!
		native := demux_fragment(init, data[moofs[0].start..])!
		assert init.tracks[0].config == track.config && native.len == samples.len
		for index in 0 .. samples.len {
			assert native[index].data == samples[index].data
		}
		assert pixels == os.read_bytes(os.join_path(dir, 'mixed_i8_32x32.yuv'))!
		unfiltered := os.read_bytes(os.join_path(dir, 'mixed_i8_32x32_unfiltered.yuv'))!
		assert unfiltered.len == pixels.len
		assert pixels[..1024] != unfiltered[..1024]
		assert pixels[1024..1536] != unfiltered[1024..1536]
	}
}

fn avc_i8_idr_counts(decoder AvcDecoder, sample Sample) ![3]int {
	width := decoder.sps.mb_width
	count := width * decoder.sps.mb_height
	nal := avc_sample_nal(sample, decoder.length_size)!
	mut bits := avc_cabac_vcl_reader(nal)!
	slice := avc_slice_header(mut bits, decoder.sps, decoder.pps)!
	mut entropy := avc_cabac_start(bits, avc_cabac_single_slice_budget(nal.len, count)!)!
	mut models := avc_cabac_i_models(slice.qp)
	mut states := []AvcCabacIState{len: count}
	mut modes := []u8{len: count * 16, init: avc_intra4_dc}
	mut delta := 0
	mut counts := [3]int{}
	for index in 0 .. count {
		x, y := index % width, index / width
		neighbors := AvcCabacINeighbors{
			left:  if x == 0 { AvcCabacIState{} } else { states[index - 1] }
			above: if y == 0 { AvcCabacIState{} } else { states[index - width] }
		}
		if models.bin(mut entropy, 3 + int(neighbors.left.i16) + int(neighbors.above.i16))! != 0 {
			assert entropy.terminate()! == 0
			mb := avc_cabac_i16_macroblock(mut entropy, mut models, neighbors, delta,
				false)!
			delta = mb.qp_delta
			states[index] = mb.state()
			counts[2]++
		} else if decoder.pps.transform8x8
			&& models.bin(mut entropy, neighbors.transform_context())! == 1 {
			mb := avc_cabac_i8_macroblock(mut entropy, mut models, neighbors, delta, x,
				y, width * 4, mut modes)!
			delta = mb.qp_delta
			states[index] = mb.state()
			counts[1]++
		} else {
			mb := avc_cabac_i4_macroblock(mut entropy, mut models, neighbors, delta, x,
				y, width * 4, mut modes)!
			delta = mb.qp_delta
			states[index] = mb.state()
			counts[0]++
		}
		entropy.end_macroblock(index + 1 == count)!
	}
	return counts
}

fn test_avc_intra8_rejects_unavailable_edges_and_transform_overflow() ! {
	mut plane := avc_plane(1, 1, 16)
	for mode in [u8(0), 1, 3, 4, 5, 6, 7, 8, 9] {
		if _ := avc_predict8(plane.pixels, 0, 0, 16, mode) {
			assert false, 'accepted an unavailable or invalid intra prediction'
		}
	}
	assert avc_predict8(plane.pixels, 0, 0, 16, 2)! == [64]int{init: 128}

	before := plane.pixels.clone()
	mut coeffs := [64]int{}
	coeffs[0] = 32768
	if _ := plane.add_residual8(0, 0, coeffs, 51) {
		assert false, 'accepted an out-of-range 8x8 coefficient'
	}
	assert plane.pixels == before
}

fn avc_i8_360p_sample_pair(dir string, name string) !(Track, []Sample) {
	data := os.read_bytes(os.join_path(dir, name + '.mp4'))!
	moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
	assert moofs.len == 2
	init := parse_init(data[..moofs[0].start])!
	views := demux_fragment(init, data[moofs[0].start..])!
	assert views.len == 2
	// The fixture returns samples beyond the lifetime of the local MP4 buffer.
	return init.tracks[0], views.map(Sample{ ...it, data: it.data.clone() })
}

fn avc_i8_check_picture(frame VideoFrame, reference []u8, index int, height int) {
	assert frame.width == 640 && frame.height == height
	y_size := 640 * height
	c_size := y_size / 4
	first := index * (y_size + 2 * c_size)
	assert frame.y == reference[first..first + y_size]
	assert frame.cb == reference[first + y_size..first + y_size + c_size]
	assert frame.cr == reference[first + y_size + c_size..first + y_size + 2 * c_size]
}

fn test_cabac_intra8_360p_pan_matches_ffmpeg_after_truncated_p() ! {
	dir := os.getenv('NICO_AVC_CABAC_I8_TESTDATA')
	if dir == '' {
		return
	}
	track, pan := avc_i8_360p_sample_pair(dir, 'pan_i8_360p')!
	ordinary_track, ordinary := avc_i8_360p_sample_pair(dir, 'testsrc2_i8_360p')!
	assert track.config == ordinary_track.config && pan[0].data == ordinary[0].data
	mut decoder := new_avc_decoder(track)!
	counts := avc_i8_idr_counts(decoder, pan[0])!
	assert counts[0] > 0 && counts[1] > 0 && counts[2] > 0
	visible := os.read_bytes(os.join_path(dir, 'pan_i8_360p.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'pan_i8_360p_coded.yuv'))!
	assert sha256.sum(visible).hex() == '832857663accab641370abc18132e2ff7a08b07080bd9f0ce01a36cffcc38d7e'
	assert visible.len == 691200 && coded.len == 706560
	for index, sample in pan {
		if index == 1 {
			mut truncated := ordinary[1].data[..ordinary[1].data.len / 2].clone()
			binary.big_endian_put_u32(mut truncated, u32(truncated.len - 4))
			if _ := decoder.decode(Sample{ ...ordinary[1], data: truncated }) {
				assert false, 'accepted a truncated P slice'
			}
		}
		out := decoder.decode(sample)!
		assert out.pts == sample.pts && out.timescale == sample.timescale
		avc_i8_check_picture(out, visible, index, 360)
		ref := decoder.reference or { return error('missing coded Intra_8x8 reference') }
		avc_i8_check_picture(ref.frames[0], coded, index, 368)
	}
	assert visible[..345600] != visible[345600..]
}
