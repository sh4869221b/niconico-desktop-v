module media

import crypto.sha256
import encoding.binary
import encoding.hex
import os

struct CabacGridFixture {
	name   string
	width  int
	height int
	config string
	nals   [4]string
	digest string
}

// All VCL NALs are native x264 output from avc_cabac_ac/generate.py.
// The final native P is entirely skipped and copies P2 pixel for pixel.
const cabac_grid_fixtures = [
	CabacGridFixture{
		name:   'grid_2x2'
		width:  32
		height: 32
		config: '0164000affe100166764000aacb44b42000003000200000300141e244d4001000668ee06cb22c0fdf8f800'
		nals:   [
			'658884affc214ecba01de41c38d4da21d9f1ef053a372e34ab3133a7ffab8bbc0f76de5f0942be4f62c25039d19373937c66f2b2a34613932a2b4506854820fad110e9ae595bdf10ab5313daaa6648f98ab0c88daf3cde3d6115afbed59412dce620fe27437b0561297b',
			'419a235f54d15cc22f9d78e24c2fef55479a85974a5e9df27040e307ec14e67ef488b12ab09051264913118938e126d4e74d21d1a5471404c15212cbbac068ef679ed9d8030890c20624e5a68ffd5b124fe0760b7c97ef39d974f42e01775a452f24fbee58',
			'419a435f60a08b947898c042f5429626f0eb9580adfaaa0e368dc28368085d56e32bfa243edb',
			'419a635ff118',
		]!
		digest: 'a468fe6630b6c537c031004f69c20f3007f2ee2a8146a8ceac14d9c5359ce57c'
	},
	CabacGridFixture{
		name:   'grid_3x1'
		width:  48
		height: 16
		config: '0164000affe100156764000aacb47d080000030008000003005078913501000668ee06cb22c0fdf8f800'
		nals:   [
			'658884affc214ecba01de41c38d4da21d9f1ef053a372e34ab3133a7ffab8bbc0f76de5f0942be4f62c25039d19373937c66f2b2a34613932a2b45068568d67d70b59f5dc2b61e470bc281cab6de58948a07c799',
			'419a235f54d15cc22f9d78e24c2fef55479a85974a5e9df27040e307ec14e67ef488b12ab09051264913118938e126d4e74d21d1a5471404c15212cbbac068ef679eab8b9e9092461fb6c28c8a5e4ae04c8d5f14',
			'419a435f6096e6c9990d21088ca8b47566f39cc39be09177197168e5fe6c0b9cd3d550cb8adb',
			'419a635ffe30',
		]!
		digest: 'deb05d632805fa467ab5b200a35945a043be276641aacc2233f975a7a120ff6d'
	},
	CabacGridFixture{
		name:   'grid_1x3'
		width:  16
		height: 48
		config: '0164000affe100156764000aacb4bd080000030008000003005078913501000668ee06cb22c0fdf8f800'
		nals:   [
			'658884affc214ecbf3a2c1307472b3e979f5be8ce81041232b29d8b5fee615b69604f2162327d2bdcbe12e9c2425e366e77dd54269945494e3073bb8f8caa00a63e2ee247cf4f3ee4f3293ac6ccb121807b2f649987ca7e766d39e35233a3ff9e88f',
			'419a235f54d15cc22f9d78e24c2fef55479a85974a5e9df27040e307ec14e67ef488b12ab0905126491334a4c10c77a5a7f98588cad9ca0260662537d61268ef679eaa437c10aa8710a995da93f7fe8ff4ecb798',
			'419a435f6096e6c9990d21088ca8b47566f39cc39be09177197168e5fe6c0b9cd3d550cb8adb',
			'419a635ffe30',
		]!
		digest: '4cf9fb48f753af317f546f153a80dfe9f32df99b32853e4fe1403df486609fac'
	},
	CabacGridFixture{
		name:   'grid_3x2'
		width:  48
		height: 32
		config: '0164000affe100166764000aacb46b42000003000200000300141e244d4001000668ee06cb22c0fdf8f800'
		nals:   [
			'658884affc214ecba01de41c2e00da21d9f1ef053a372e3987992f876922b8bbc0f76de5f0942be4f62c25039d19373937c78af074e8c272654568a0d0ad1acfae16b3ebb856c3c8e178501f2effd8129140f8ec46155fdc49cee1bab80b2ac1140b0bbe48db0e7dc6c656c2ba651b15951b45bc7962d6bc5f89516b88f1480199e3217ed1217ce453fa93f474f9',
			'419a235f54d15cc22f9d78e24c2fef55479a85974a5e9df27040e307ec14e67ef488b12ab09051264913118938e126d4e74d21d1a5471404c15212cbbac068ef679eab8b9e9092461fb6c28c8a5e4ae04c8d5d30d78ce7654fdfc168d9912dbfece80d3953c8d78d6cb5ba88cf6cfb8f5bd6af295c8f3bb560cb84a9d73dda64e0',
			'419a435f60a08bffd0631ff5e509057a8fde9a40598fa5a047f348f756ff582570a73ff6a18e67c86ab4137e24f3f38225e4d447b7c5d2120187b858d2e6b5c44fa7836f8334a8909979dd44cc747adf8b9cdadb12735453a6e0fed26904c3482fe6cf00c036cd7eaad3bf761dbc8085acdeb25d5968e4f69a4dfb2f4dd7a3519237ab46d715895c23d32197bedfc64324a218c2465fef46c19a7a8ab29e74933adf2c17',
			'419a635fe7f2',
		]!
		digest: '64d74ff6c7c5cedc88d36c6926adda5ab885d4716366e074807aa225380aa2de'
	},
	CabacGridFixture{
		name:   'grid_2x3'
		width:  32
		height: 48
		config: '0164000affe100166764000aacb44f42000003000200000300141e244d4001000668ee06cb22c0fdf8f800'
		nals:   [
			'658884affc214ecbf3a2c1307472b3e979f5be8ce81041232b29d8b5fee615b69604f2162327d36de5f0974e1212f1b4adf2b46eeba62a4a71839ddc7c5ecb4f32f17147fe6f95ca083eb5da690172b8f657a356d8d2ac4108539a7eef46cec85c56ebda2b55ac23f814230ebfab318356009da9970e8444e2f102de157e932fff38de8e5ba0d86d501b2e993503351e9ae150f9fcc3341521f9f503e69d1ef8a236489b24826411ab',
			'419a235f54d15cc22f9d78e24c2fef55479a85974a5e9df27040e307ec14e67ef488b12ab09051264913118938e126d4e74d21d1a5471404c15212cbbac068ef679ed9d8030890c20624e5a68ffd5b124fe0760b7c97ef39d974f42e01775a452f24fbe7d040ef1ae0e700ad5e2e8b8287aa67295c8f3bb560cb8459abe7c9b9e0',
			'419a435f60a08bffd0631ff5e509057a8fde9a40598fa5a047f348f756ff582570a73ff6a18e67c86ab4137e24f3f38225e4d447b7c5d2120187b858d2e6b5c44fa7836f8334a8909979dd44cc747adf8bd1c09b0facc94be8fe5ea03d4ea99ff5fc38bcf5fedad47eb2b037f738763cdff7a29488285741711fea3d1baa379221ee15af85f2c4ae10cd8fb3f6780fd13de4f243c11f6940a19a7a8aa99b0d3aec428d1f',
			'419a635fe7f2',
		]!
		digest: '1cc591e12c31caa348853c8f6bee7fabd3b6988d61918ba88f75997050cda8eb'
	},
	CabacGridFixture{
		name:   'grid_3x3'
		width:  48
		height: 48
		config: '0164000affe100166764000aacb46f42000003000200000300141e244d4001000668ee06cb22c0fdf8f800'
		nals:   [
			'658884affc214ecc043df1c480d1d0efbf34b4ca3392d295d5fbe731ced11b27ff48d319cbe9a21e6ea8421d565e5f10f3dd1e39c1e765350dafb653e476c5c2cca7d0b54d0f4c71c9f277fa3948b9b5086ad2d67de28fab538a06cfe53d266279e443d5d3f1e67fa3a9976d570554f4007b926bff8e32e46497cd1bf7491bef95bd90619703b958a337c65d78acba7469734963129fcce48c43409607716bfbc7e4ecc93c396e3128a6a5ff30e65a3599b0e3d165cd281d644dd18fdc35f73200b5f44b28ce6bda63c12d5942bd0f898fc580f474eb199ecf5eb78ae08e22ef74057021a85e972e044024a5aa781827406c7b2b9478033fe1bf20285f67f72edadd96b210069a91e2b2e7a481e75545',
			'419a235f54d15cc22f9d78e24c2fef55479a85974a5e9df27040e307ec14e67ef488b12ab09051264913118938e126d4e74d21d1a5471404c15212cbbac068ef679eab8b9e9092461fb6c28c8a5e4ae04c8d5d30d78ce7654fdfc168d9912dbfece80d3953c8d78d6cb5ba88cf6cfb8f5bd6af295c8f3bb560cb84a9d73dda320c9f5064fcc39a0cddc0b9d9bbf4d1ef9037e0c690b61a53765477787156f835c7f0f3eec918d780',
			'419a435fe5456cae70323d9386e9d56f1f11a3c7ae40409f0a1ea1733d9cc197bee6b9c383521f',
			'419a635fe4f880',
		]!
		digest: '9fc9b5b12031519b5d5d7d891e55f6152086a7145c494d04c7fcf7acd37c6e5e'
	},
]!

fn cabac_grid_samples(track Track, nals []string) ![]Sample {
	mut samples := []Sample{cap: nals.len}
	for i, raw in nals {
		nal := hex.decode(raw)!
		mut payload := []u8{len: 4, cap: 4 + nal.len}
		binary.big_endian_put_u32(mut payload, u32(nal.len))
		payload << nal
		samples << Sample{
			track_id:  track.id
			data:      payload
			dts:       i64(240000 * i)
			pts:       i64(240000 * i)
			duration:  240000
			timescale: track.timescale
			sync:      i == 0
		}
	}
	return samples
}

fn test_cabac_native_grid_with_later_native_reference() ! {
	dir := os.getenv('NICO_AVC_CABAC_AC_TESTDATA')
	for fixture in cabac_grid_fixtures {
		track := Track{
			id:        1
			codec:     .avc
			timescale: 1200000
			config:    hex.decode(fixture.config)!
		}
		samples := cabac_grid_samples(track, fixture.nals[..])!
		if dir != '' {
			data := os.read_bytes(os.join_path(dir, fixture.name + '.mp4'))!
			moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
			assert moofs.len == samples.len
			init := parse_init(data[..moofs[0].start])!
			assert init.tracks[0].config == track.config
			native := demux_fragment(init, data[moofs[0].start..])!
			assert native == samples
		}

		mut decoder := new_avc_decoder(track)!
		if fixture.width == 32 && fixture.height == 32 {
			cabac_grid_verify_syntax(decoder, samples)!
		}
		size := fixture.width * fixture.height * 3 / 2
		mut pixels := []u8{cap: samples.len * size}
		for sample in samples {
			frame := decoder.decode(sample)!
			assert frame.width == fixture.width && frame.height == fixture.height
			assert frame.pts == sample.pts && frame.timescale == sample.timescale
			pixels << frame.y
			pixels << frame.cb
			pixels << frame.cr
		}
		assert pixels.len == 4 * size
		assert pixels[..size] != pixels[size..2 * size]
		assert pixels[size..2 * size] != pixels[2 * size..3 * size]
		assert pixels[2 * size..3 * size] == pixels[3 * size..]
		assert sha256.sum(pixels).hex() == fixture.digest
		if dir != '' {
			assert pixels == os.read_bytes(os.join_path(dir, fixture.name + '.yuv'))!
		}
	}
}

fn test_cabac_native_grid_dc_flags_from_both_neighbors() ! {
	grid := cabac_grid_fixtures[0]
	track := Track{
		id:        1
		codec:     .avc
		timescale: 1200000
		config:    hex.decode(grid.config)!
	}
	// The last I16 MB reads ctx85/97 when both DC neighbour flags are zero.
	// The last P MB reads ctx100 when both chroma DC neighbour flags are one.
	vectors := [
		['658884affeee877ae8acccbe04e23449dd37'],
		[grid.nals[0], '419a235f6486def16005982f819eee0a302efc7a85f0'],
	]
	digests := ['690a18bf0397bc1a377695492c5e7b4bab3a3e42f0b500d2da070061e3e4abf9',
		'e08a2d62bd6122ac739044f1b9b512f88f12f49887e160c8a07a8857da1ed23e']!
	names := ['grid_i_dc', 'grid_p_dc']!
	dir := os.getenv('NICO_AVC_CABAC_AC_TESTDATA')
	for i, nals in vectors {
		mut decoder := new_avc_decoder(track)!
		mut pixels := []u8{cap: 1536 * nals.len}
		for sample in cabac_grid_samples(track, nals)! {
			frame := decoder.decode(sample)!
			pixels << frame.y
			pixels << frame.cb
			pixels << frame.cr
		}
		assert sha256.sum(pixels).hex() == digests[i]
		if dir != '' {
			assert pixels == os.read_bytes(os.join_path(dir, names[i] + '.yuv'))!
		}
	}
}

fn test_cabac_rejects_a_fifth_macroblock_on_either_axis() ! {
	// Uncropped 80x16 and 16x80 High/CABAC SPS/PPS from synthetic gray x264 input.
	for config in [
		'0164000affe100176764000aacb42f6022000003000200000300141e244d4001000668ee06cb22c0fdf8f800',
		'0164000affe100176764000aacb4976022000003000200000300141e244d4001000668ee06cb22c0fdf8f800',
	] {
		if _ := new_avc_decoder(Track{
			id:        1
			codec:     .avc
			timescale: 1200000
			config:    hex.decode(config)!
		})
		{
			assert false, 'accepted an unverified CABAC picture dimension'
		} else {
			assert err.msg() == 'High AVC CABAC picture exceeds the supported macroblock dimensions'
		}
	}
}

fn cabac_grid_verify_syntax(decoder AvcDecoder, samples []Sample) ! {
	idr := avc_sample_nal(samples[0], decoder.length_size)!
	mut header := avc_cabac_vcl_reader(idr)!
	slice := avc_slice_header(mut header, decoder.sps, decoder.pps)!
	mut entropy := avc_cabac_start(header, avc_cabac_single_slice_budget(idr.len, 4)!)!
	mut models := avc_cabac_i_models(slice.qp)
	mut states := [4]AvcCabacIState{}
	for pos in 0 .. 4 {
		left := if pos % 2 != 0 { states[pos - 1] } else { AvcCabacIState{} }
		above := if pos >= 2 { states[pos - 2] } else { AvcCabacIState{} }
		assert models.bin(mut entropy, 3 + int(left.i16) + int(above.i16))! == 1
		assert entropy.terminate()! == 0
		mb := avc_cabac_i16_macroblock(mut entropy, mut models, AvcCabacINeighbors{left, above},
			0)!
		assert mb.luma_mode == if pos >= 2 {
			AvcPrediction.vertical
		} else {
			AvcPrediction.dc
		}
		assert mb.chroma_mode == if pos == 3 {
			2
		} else {
			0
		}
		assert mb.luma_ac.flags != 0 && mb.chroma.cb_ac.flags != 0 && mb.chroma.cr_ac.flags != 0
		states[pos] = mb.state()
		entropy.end_macroblock(pos == 3)!
	}
	for idx in 1 .. samples.len {
		nal := avc_sample_nal(samples[idx], decoder.length_size)!
		mut p_header := avc_cabac_vcl_reader(nal)!
		qp, _ := avc_p_header(mut p_header, decoder.sps, decoder.pps, u32(idx))!
		mut bins := avc_cabac_start(p_header, avc_cabac_single_slice_budget(nal.len, 4)!)!
		mut prob := avc_cabac_p_models(qp)
		mut history := [4]AvcCabacPState{}
		mut deltas := avc_motion_grid(2, 2)
		for pos in 0 .. 4 {
			left := if pos % 2 != 0 { history[pos - 1] } else { AvcCabacPState{} }
			above := if pos >= 2 { history[pos - 2] } else { AvcCabacPState{} }
			mb := avc_cabac_p_macroblock(mut bins, mut prob, decoder.pps.transform8x8,
				AvcCabacPNeighbors{left, above}, 0, pos, mut deltas)!
			assert mb.skipped == (idx == 3 || (idx == 2 && pos != 0))
			if !mb.skipped {
				assert mb.pattern == 15 && mb.luma_flags != 0 && mb.chroma_pattern == 2
				assert mb.chroma.cb_ac.flags != 0 && mb.chroma.cr_ac.flags != 0
				assert mb.parts[0].mvd == if idx == 1 && pos == 0 {
					AvcMotion{8, 8}
				} else {
					AvcMotion{}
				}
			}
			history[pos] = mb.state()
			bins.end_macroblock(pos == 3)!
		}
	}
}
