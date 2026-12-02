module media

import crypto.sha256
import encoding.binary
import encoding.hex
import os

struct CabacNxNFixture {
	name           string
	width          int
	height         int
	config         string
	samples        [4]string
	i4_mask        int
	mode_mask      int
	skip_masks     [3]int
	filtered_first [3]int
	filtered_last  [3]int
	digest         string
}

// Effective slice bytes, modes and pixel digests are pinned independently
// of the decoder. x264 generated every VCL NAL in these sequences.
const cabac_nxn_fixtures = [
	CabacNxNFixture{
		name:           'mixed_32x32'
		width:          32
		height:         32
		config:         '0164000affe100166764000aacb44b42000003000200000300141e244d4001000668ee06cb22c0fdf8f800'
		samples:        [
			'00000173658884cc4ffc214ecba01de41cacfa2c01528d8c5b276da44882a0c181cd68080404cd64d7feaa8aefb05472dfd026d02eaa843131ed0138cc14a6bec8262dc56ee3a6ce9cf6386b91880a040b3686bff879d27d9907e954ce9b13dea76605d43375594777808292bb7adab815cf3a1e838689a1d4e8df22137e330520f6589c9f826ab01e47a24716c4394d8b2cabc106cd47d1ea33a02d1fe62ab8d51edb3fbed845ab41ba239ceb3e5b906651caafb603a2c35d1b212c3afce6c30ba73b0db708702ea0d8182d99251f26b9292a1e1203d89ac69f8b904054ea0c9144c04436798a58d055f6fd5ba9ef8cd0194a0e7aef344f7ad4c8d1f871332ff692db0127a1acf74043501635e467ad58adc812e2226a98f787cf2a2332744ac35ae98a913c4df09015d07f099908727fa71131a551d9c79d7585855af445a419c7d786d52dc8c0cdf24706aec5782b0764f3d826a69ee8f4c71e29fe9eedf6e817139cc2f9504f907fa4a7e1a4bad95056b8054283af',
			'0000000a419a23989f54c451f5c0',
			'0000000d419a43989f63da0e991fb8fdb7',
			'00000007419a63989ff118',
		]!
		i4_mask:        0xe
		mode_mask:      0x1bf
		skip_masks:     [
			14,
			14,
			15,
		]!
		filtered_first: [
			262,
			11,
			11,
		]!
		filtered_last:  [
			253,
			9,
			9,
		]!
		digest:         'a8fe23872f3753bbefac8253ff7ae09480f3419fed4690f1cb79f0c3ce8b6e28'
	},
	CabacNxNFixture{
		name:           'mixed_64x64'
		width:          64
		height:         64
		config:         '0164000affe100166764000aacb421342000000300200000030141e244d401000668ee06cb22c0fdf8f800'
		samples:        [
			'00000652658884cc4ffc214ecba01de41cacfa2c01528d8c5b276da44882a0c181cd68080404cd64d7fe58e7df1709ff48167ccfb9d5919131f3d9bcb7f712e3bf532f853a8d58019026bf2bf43777867154385e51bc7fae17ed84d5e7fcb66d0e45542b25983b768522f60bfe9125a86b68f92bfaaaeef086b213a27c669dee782c083f45494f6ea5020cd358ba1ea11adb9692c6b5212080cd28b1dcf76d1c7ce2e7d8dc629a4863c66a50b3ad95d59e3d28fd6cd4abaf4920f474c90bfdd6ba37381234352f1411bf161e537e0bd6d16367cb0b83f667c2189953e83753df099d4fcb92139231aeef47755ddeba3e6f29fd3a2b07b35ca68d0f313c6dcc5753e13de25059c949017c14b142237c97be42d17d43ba25afeefd4465eabf6f41e5c5b753452ba91914c6c44243683e9b62db3c0af0bbc782c666ac42f307efab1e4711e5f5df8f7134aede7cf3f10f8ebdcf08a10b83574eaeb30b77877af39ca7098ca9547f0803e84dd13d0ca1369e187c470686c71cbeb329d078a296ba212151b59aa6183fe29d76c0e5d8f2eb4fa71d5569ec83487bab15e664254a1121f2266cf2ec2dfd6761c53de54c429a2798580aa20534939dacc5c69ba4d1017e7d07778aeabf83050b99b551c6463e84704738d5d905da28b00547427c0069ca8d54a94958e0dc1a86bb5c813f3dc97d9a3b947cdd843ee845722ef7513986422affa5e3344311cc64428523fb38f99360984a82ad1e6c3a2a8eff7371d3e68b968fa6498c8f34f4820bd99b5a3581594892685dd49240078368d9db45e496ddd340c6ba1ccd3f941c1e1fa296c5e69745588a8160ca51daf91f63e0dde316f63f0caa02247a986db208f8082fd75dad9f289811761c9ecafd3601dd0d6719d2c2e43a71e1311af3845ac8eeaae124ea89abc94d9ce2d811d5f4f23cf072b5891217db3b67210c5e4b642958aef07f39e977a0d958b12b00efdbbe75f6199b6f3e4bb4bee982acece4d342f81695cc03f8b3acf6c1dc16cdb2676fda9b13fcacb730827401fedaa55f74ca4122e0e5886d0b965e46b30608bbf8151671d63e55644b7ed137c5008db4d2a3ce4a385c7ff5a90a04c0e8d72141002a53015797ef6368f1ab631173d50d327daf56bfc29ba04a57bfb195d3aa201c3594acfb081e84b1af82cc855c39b08b4820c18aab464c6f32111e5f5d46d7c5228eef8536c5dfc2a9b48462802458e26a86830c43de89b721f3cfd42bc456dbd00b32755b133e24fb86e716b3522b2b068b71beb35efe921d6a9ccfadcb481f85427a262530f9a19df55720a1ab56c4b3ce3a4f6ad5af8b915b4f5771b3870b795b1aa9690c7eb4751db1a88a0348c5fca37a4f8c51769bf38710cae3a0631e9e4155b46f0bd982eb070beb5277819f5f6720427085a8d3de07e1632adb7b582c430a71d0e76f4c916f9a4b571c778b5c93c3c9ce276c841d2b901fc747037e03c5bac3b6bac330c4772db03c63c92b48a1d2574e76bf0cfdb20b2039589537aec5c5f1dad6d53e013f92b31a6e312ba812195afb44ce3234e50980a5f7737dae5dffe0aa3705ca1cad4bc0ec575ea2ce60337e99251fad92b451983dd4e973d9976c3763a05cadfb587e9e4aab97fc21e34c823408446a94e32bf615b12f4b110b923e638a4ea35ca79690765391c5cb675c90ad914a3d2e29208509db30843e038aef011d554f9a3467d0fbf7336105c6169fe0ac9677e66aa3e471283074df644955343596d50f42d5c3a5e7d74cc0c41ccf91534ead69424237aa4202b7446b766309650ee8d0fad61c97937133403f2abdccf5e08308b65f1311d9969dacd756c478dcd3afe68ba4904e4e7f6d2b53d244551a3575f6e9381efc7463046ea2e0947ce7a2d027796a3350b65c8c69fd6159ca8315bcc539ef5d66012cb1ead12a84dba09fa11ec995d7fc16a903dbb0b437afcc671793ccc688d401f16aaff2da6b379310af8270b5c4d25939a30a73730b17a5cb72a5e76b9a2350c7368613a79812754ade67556e0a5158aeaf04e18477c62357fd06585f1aa94ada3df405afe7b4fadd187b4b4f82bde5e0fcce4422dd62e8ba4c40bb9118da630dcc54edddf571eb0383181586c84a35ca26725f712cffdf4ebd8d676df56c9d5ce44d91f5d9dd25fce520556df54524b9f15d088dd5f4a8ec9f8e4f8c33568d138a474ca8c99d5476c073abb8398638674a1d47e21ff0d0e20b5ce77de0aa74d6d852baa698bd359dd6fc606d6986ffee534cb72cadc78ddf86d618f541',
			'00000033419a23989f54b93897a851e6862fef55479a85974a5e9df27040e307ec14e67ef488b12ab09051264912ffad1eaf1f1c992c26',
			'0000002c419a43989fe4514d9d6bf1531c4985fdeaa8f350b2e94bd3be4e081c60fd829ccfde91162556120a24c922ef',
			'00000008419a63989fe44df8',
		]!
		i4_mask:        0x5ada
		mode_mask:      0x1ff
		skip_masks:     [
			61152,
			32767,
			65535,
		]!
		filtered_first: [
			1123,
			121,
			121,
		]!
		filtered_last:  [
			1182,
			131,
			131,
		]!
		digest:         '4664c8ae01d9385d806718471ed74f77e994a938c50acc2a349b427ea2f1980c'
	},
	CabacNxNFixture{
		name:           'mixed_reverse'
		width:          32
		height:         32
		config:         '0164000affe100166764000aacb44b42000003000200000300141e244d4001000668ee06cb22c0fdf8f800'
		samples:        [
			'000000f5658884cc4f87cb3ba8edc9ea54cc6c6b37649c83c7417c2e6998e1f00ff145cfdcea96eb52c8d529205119919284c77b77c4fb8d1733ba3a1b52a690069f0dbb722be7ca987cc78c3952ef20cd9deb7bec35c7b0a95a83df0a3ea138b49be7fbe18c3f9924e816a528af72d7da49bd5125bdf9f3d3a84d9a51d5786a0afeb5f5ba901342bd641052278619966a6242fba75e540ba3286d3558571f3f8a89ca841cd1a2c1eba0b0d33ea8ae537bedbe147b8d174593d71805f7354219de04570393b32f95dd48f2525ec5659f208876dca0c091cbfd400e0fb1bd9f8c542d177d4ae96535fac339ca790cb66063bc69fcfd8e137839',
			'',
			'',
			'',
		]!
		i4_mask:        0x1
		mode_mask:      0x1dc
		skip_masks:     [
			0,
			0,
			0,
		]!
		filtered_first: [
			0,
			0,
			0,
		]!
		filtered_last:  [
			0,
			0,
			0,
		]!
		digest:         '8ea13699639f06336e2545f9dbc354d167fa3d7dcbbdb8dfde7abbb475ef0f6a'
	},
]!

struct CabacNxNBoundary {
	name     string
	width    int
	height   int
	i4_count int
	digest   string
}

const cabac_nxn_boundaries = [
	CabacNxNBoundary{
		name:     'mixed_16x64'
		width:    16
		height:   64
		i4_count: 2
		digest:   '147fdd01971adda5873e14c9deedfed21f9448e31d537d496dd4ff8d31700b74'
	},
	CabacNxNBoundary{
		name:     'mixed_32x64'
		width:    32
		height:   64
		i4_count: 4
		digest:   '504ae3a7f0de29c59eb9c29c71d713f5897969dfa611b6bc3c37f8c63fc37b64'
	},
	CabacNxNBoundary{
		name:     'mixed_48x64'
		width:    48
		height:   64
		i4_count: 7
		digest:   'a5a7e2a5a06b717fd10f4c68ae665f0a0245be065fc29631ebc3a5b0da836eb5'
	},
	CabacNxNBoundary{
		name:     'mixed_64x16'
		width:    64
		height:   16
		i4_count: 2
		digest:   'db469e8709fbf740cc94ab195095f89942ac314d7778144f942c1eb2ab9bb1fb'
	},
	CabacNxNBoundary{
		name:     'mixed_64x32'
		width:    64
		height:   32
		i4_count: 4
		digest:   '08e683acece730daa26cc19fb513d47995a59c55f862ffd0be217ed14f390cb6'
	},
	CabacNxNBoundary{
		name:     'mixed_64x48'
		width:    64
		height:   48
		i4_count: 8
		digest:   'd2572f1e412a5c64e754172d2ee51e9b221c868e2f02d905acdfe44ed685ea76'
	},
]!

const cabac_i8_avcc = '0164000affe100156764000aacb4f42000000300200000030141e244d401000668ee0352c8b0fdf8f800'
const cabac_i8_sample = '00000051658884af5964b4bb0088872cb4dbceac1b64c27fbe398d2e023d4877218c70b3d46b97c7e96282d72d2ffb0e865b867b56134296b29a5daeb519e20e9a3331807fb760a9f1ed7d4004dc648ed5d89ddc39'

fn cabac_nxn_track(config string) !Track {
	return Track{
		id:        1
		codec:     .avc
		timescale: 1200000
		config:    hex.decode(config)!
	}
}

fn cabac_nxn_sample(data string, index int) !Sample {
	return Sample{
		track_id:  1
		data:      hex.decode(data)!
		dts:       i64(240000 * index)
		pts:       i64(240000 * index)
		duration:  240000
		timescale: 1200000
		sync:      index == 0
	}
}

fn cabac_nxn_fmp4(dir string, name string) !(Track, []Sample) {
	data := os.read_bytes(os.join_path(dir, name + '.mp4'))!
	moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
	if moofs.len == 0 {
		return error('missing generated CABAC fixture fragments')
	}
	init := parse_init(data[..moofs[0].start])!
	samples := demux_fragment(init, data[moofs[0].start..])!
	// Retain independent bytes when returning samples beyond the fMP4 buffer.
	return init.tracks[0], samples.map(Sample{ ...it, data: it.data.clone() })
}

fn test_cabac_native_mixed_intra_and_reference() ! {
	dir := os.getenv('NICO_AVC_CABAC_NXN_TESTDATA')
	for fixture in cabac_nxn_fixtures {
		track := cabac_nxn_track(fixture.config)!
		mut samples := []Sample{}
		for i, raw in fixture.samples {
			if raw != '' {
				samples << cabac_nxn_sample(raw, i)!
			}
		}
		if dir != '' {
			native_track, native := cabac_nxn_fmp4(dir, fixture.name)!
			assert native_track.config == track.config && native == samples
		}
		decoder := new_avc_decoder(track)!
		i4_mask, mode_mask, _ := cabac_nxn_idr_syntax(decoder, samples[0])!
		assert i4_mask == fixture.i4_mask, fixture.name
		assert mode_mask == fixture.mode_mask, fixture.name
		for i in 1 .. samples.len {
			assert cabac_nxn_p_skip_mask(decoder, samples[i], i)! == fixture.skip_masks[i - 1]
		}

		pixels := cabac_nxn_pixels(track, samples, fixture.width, fixture.height)!
		assert sha256.sum(pixels).hex() == fixture.digest
		size := fixture.width * fixture.height * 3 / 2
		if samples.len == 4 {
			assert pixels[..size] != pixels[size..2 * size]
			assert pixels[size..2 * size] != pixels[2 * size..3 * size]
			assert pixels[2 * size..3 * size] == pixels[3 * size..]
		}
		if dir != '' {
			assert pixels == os.read_bytes(os.join_path(dir, fixture.name + '.yuv'))!
			if samples.len == 4 {
				control := os.read_bytes(os.join_path(dir, fixture.name + '_unfiltered.yuv'))!
				assert control.len == pixels.len
				luma_size := fixture.width * fixture.height
				first := cabac_nxn_plane_diffs(pixels[..size], control[..size], luma_size)
				last := cabac_nxn_plane_diffs(pixels[3 * size..], control[3 * size..],
					luma_size)
				for plane in 0 .. 3 {
					assert first[plane] == fixture.filtered_first[plane]
					assert last[plane] == fixture.filtered_last[plane]
				}
			}
		}
	}
}

fn test_cabac_native_mixed_boundary_geometries() ! {
	dir := os.getenv('NICO_AVC_CABAC_NXN_TESTDATA')
	if dir == '' {
		return
	}
	for fixture in cabac_nxn_boundaries {
		track, samples := cabac_nxn_fmp4(dir, fixture.name)!
		assert samples.len == 2
		decoder := new_avc_decoder(track)!
		_, _, i4_count := cabac_nxn_idr_syntax(decoder, samples[0])!
		assert i4_count == fixture.i4_count
		assert cabac_nxn_p_skip_mask(decoder, samples[1], 1)! == (1 << (fixture.width * fixture.height / 256)) - 1
		actual := cabac_nxn_pixels(track, samples, fixture.width, fixture.height)!
		size := fixture.width * fixture.height * 3 / 2
		assert actual[..size] == actual[size..]
		assert actual == os.read_bytes(os.join_path(dir, fixture.name + '.yuv'))!
		assert sha256.sum(actual).hex() == fixture.digest
	}
}

fn test_cabac_native_intra8x8_rejects_nonzero_slice_padding() ! {
	mut decoder := new_avc_decoder(cabac_nxn_track(cabac_i8_avcc)!)!
	assert decoder.pps.transform8x8
	if _ := decoder.decode(cabac_nxn_sample(cabac_i8_sample, 0)!) {
		assert false, 'accepted nonzero CABAC padding after Intra_8x8'
	} else {
		assert err.msg() == 'nonzero codec alignment padding'
	}
}

fn cabac_nxn_pixels(track Track, samples []Sample, width int, height int) ![]u8 {
	mut decoder := new_avc_decoder(track)!
	mut pixels := []u8{cap: samples.len * width * height * 3 / 2}
	for i, sample in samples {
		// A valid prefix after a truncated mixed IDR or P can still be retried.
		if i <= 1 {
			mut short := sample.data[..sample.data.len - 1].clone()
			binary.big_endian_put_u32(mut short, u32(short.len - 4))
			if _ := decoder.decode(Sample{ ...sample, data: short }) {
				assert false, 'accepted a truncated mixed reference sequence'
			}
		}
		frame := decoder.decode(sample)!
		assert frame.width == width && frame.height == height
		assert frame.pts == sample.pts && frame.timescale == sample.timescale
		pixels << frame.y
		pixels << frame.cb
		pixels << frame.cr
	}
	return pixels
}

fn cabac_nxn_plane_diffs(actual []u8, control []u8, luma_size int) [3]int {
	mut counts := [3]int{}
	for i, sample in actual {
		if sample != control[i] {
			plane := if i < luma_size {
				0
			} else if i < luma_size * 5 / 4 {
				1
			} else {
				2
			}
			counts[plane]++
		}
	}
	return counts
}

fn cabac_nxn_idr_syntax(decoder AvcDecoder, sample Sample) !(int, int, int) {
	width := decoder.sps.mb_width
	count := width * decoder.sps.mb_height
	nal := avc_sample_nal(sample, decoder.length_size)!
	mut header := avc_cabac_vcl_reader(nal)!
	slice := avc_slice_header(mut header, decoder.sps, decoder.pps)!
	assert slice.qp == 20 && slice.deblock == AvcDeblock{true, 6, 4}
	assert decoder.pps.transform8x8
	mut bins := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, count)!)!
	mut models := avc_cabac_i_models(slice.qp)
	mut states := []AvcCabacIState{len: count}
	mut modes := []u8{len: count * 16, init: avc_intra4_dc}
	mut previous_delta := 0
	mut i4_mask := 0
	mut mode_mask := 0
	mut i4_count := 0
	mut colored_i4 := false
	for pos in 0 .. count {
		x, row := pos % width, pos / width
		left := if x > 0 { states[pos - 1] } else { AvcCabacIState{} }
		above := if row > 0 { states[pos - width] } else { AvcCabacIState{} }
		neighbors := AvcCabacINeighbors{left, above}
		if models.bin(mut bins, 3 + int(left.i16) + int(above.i16))! == 0 {
			assert models.bin(mut bins, neighbors.transform_context())! == 0
			mb := avc_cabac_i4_macroblock(mut bins, mut models, neighbors, previous_delta,
				x, row, width * 4, mut modes)!
			i4_mask |= 1 << pos
			i4_count++
			for y in 0 .. 4 {
				for bx in 0 .. 4 {
					mode := int(modes[(row * 4 + y) * width * 4 + x * 4 + bx])
					mode_mask |= 1 << mode
				}
			}
			colored_i4 = colored_i4
				|| (mb.luma.flags != 0 && mb.chroma.cb_ac.flags != 0 && mb.chroma.cr_ac.flags != 0)
			previous_delta = mb.qp_delta
			states[pos] = mb.state()
		} else {
			assert bins.terminate()! == 0
			mb := avc_cabac_i16_macroblock(mut bins, mut models, neighbors, previous_delta,
				false)!
			previous_delta = mb.qp_delta
			states[pos] = mb.state()
		}
		bins.end_macroblock(pos + 1 == count)!
	}
	assert i4_count > 0 && i4_count < count && colored_i4
	return i4_mask, mode_mask, i4_count
}

fn cabac_nxn_p_skip_mask(decoder AvcDecoder, sample Sample, frame_num int) !int {
	width := decoder.sps.mb_width
	count := width * decoder.sps.mb_height
	nal := avc_sample_nal(sample, decoder.length_size)!
	mut header := avc_cabac_vcl_reader(nal)!
	p_slice := avc_p_header(mut header, decoder.sps, decoder.pps, u32(frame_num))!
	qp := p_slice.qp
	deblock := p_slice.deblock
	assert deblock == AvcDeblock{true, 6, 4}
	mut bins := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, count)!)!
	mut models := avc_cabac_p_models(qp)
	mut states := []AvcCabacPState{len: count}
	mut deltas := avc_motion_grid(width, decoder.sps.mb_height)
	mut previous_delta := 0
	mut skip_mask := 0
	for pos in 0 .. count {
		left := if pos % width > 0 { states[pos - 1] } else { AvcCabacPState{} }
		above := if pos >= width { states[pos - width] } else { AvcCabacPState{} }
		mb := avc_cabac_p_macroblock(mut bins, mut models, decoder.pps.transform8x8, AvcCabacPNeighbors{left, above},
			previous_delta, pos, mut deltas, 1)!
		if mb.skipped {
			skip_mask |= 1 << pos
		}
		previous_delta = mb.qp_delta
		states[pos] = mb.state()
		bins.end_macroblock(pos + 1 == count)!
	}
	return skip_mask
}
