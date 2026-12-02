module media

import crypto.sha256
import encoding.binary
import encoding.hex
import os

struct CabacI16Fixture {
	name      string
	idr       string
	pixels    [3]u8
	idr_dc    [3]int
	stop_bits int
}

const cabac_i16_fixtures = [
	CabacI16Fixture{
		name:      'luma_dc'
		idr:       '658884affeedcfe0523737'
		pixels:    [u8(96), 128, 128]!
		idr_dc:    [-79, 0, 0]!
		stop_bits: 80
	},
	CabacI16Fixture{
		name:      'color_dc'
		idr:       '658884affe841fc0a3bae46cb07aff'
		pixels:    [u8(100), 109, 115]!
		idr_dc:    [-69, -30, -21]!
		stop_bits: 112
	},
]!

fn cabac_i16_length_prefixed(raw string) ![]u8 {
	nal := hex.decode(raw)!
	mut data := []u8{len: 4, cap: 4 + nal.len}
	binary.big_endian_put_u32(mut data, u32(nal.len))
	data << nal
	return data
}

// Native avcC and slice bytes from the synthetic generator. Storing the
// vectors here keeps default tests offline and adds no media files.
fn cabac_i16_samples(fixture CabacI16Fixture) !(Track, []Sample) {
	track := Track{
		id:        1
		codec:     .avc
		timescale: 1200000
		config:    hex.decode('0164000affe100156764000aacb4f42000000300200000030141e244d401000668ee06cb22c0fdf8f800')!
	}
	mut samples := []Sample{}
	for i, raw in [fixture.idr, '419a235f64866d9c', '419a435ffec0'] {
		samples << Sample{
			track_id:  track.id
			data:      cabac_i16_length_prefixed(raw)!
			dts:       i64(240000 * i)
			pts:       i64(240000 * i)
			duration:  240000
			timescale: track.timescale
			sync:      i == 0
		}
	}
	return track, samples
}

fn cabac_i16_verify_syntax(decoder AvcDecoder, samples []Sample, fixture CabacI16Fixture) ! {
	idr := avc_sample_nal(samples[0], decoder.length_size)!
	mut header := avc_cabac_vcl_reader(idr)!
	slice := avc_slice_header(mut header, decoder.sps, decoder.pps)!
	assert slice.qp == 20
	assert !slice.deblock.enabled
	mut a := avc_cabac_start(header, avc_cabac_single_slice_budget(idr.len, 1)!)!
	mut models := avc_cabac_i_models(slice.qp)
	assert models.bin(mut a, 3)! == 1
	assert a.terminate()! == 0 // Compressed I16, not I_PCM.
	mb := avc_cabac_i16_macroblock(mut a, mut models, AvcCabacINeighbors{}, 0, false)!
	assert mb.luma_dc.values[0] == fixture.idr_dc[0]
	assert mb.luma_dc.count == 1
	assert mb.chroma.cb_dc.values[0] == fixture.idr_dc[1]
	assert mb.chroma.cr_dc.values[0] == fixture.idr_dc[2]
	assert mb.chroma.cb_dc.count == int(fixture.idr_dc[1] != 0)
	assert mb.chroma.cr_dc.count == int(fixture.idr_dc[2] != 0)
	a.end_macroblock(true)!
	assert a.bits.pos == fixture.stop_bits

	p := avc_sample_nal(samples[1], decoder.length_size)!
	mut p_header := avc_cabac_vcl_reader(p)!
	p_slice := avc_p_header(mut p_header, decoder.sps, decoder.pps, 1)!
	qp := p_slice.qp
	mut entropy := avc_cabac_start(p_header, avc_cabac_single_slice_budget(p.len, 1)!)!
	mut p_models := avc_cabac_p_models(qp)
	mut deltas := avc_motion_grid(1, 1)
	p_mb := avc_cabac_p_macroblock(mut entropy, mut p_models, decoder.pps.transform8x8,
		AvcCabacPNeighbors{}, 0, 0, mut deltas, 1)!
	assert !p_mb.skipped
	assert p_mb.parts[0].mvd == AvcMotion{}
	assert p_mb.pattern == 0
	assert p_mb.chroma.cb_dc.values[0] == 1
	assert p_mb.chroma.cr_dc.values[0] == -1
	assert p_mb.chroma.cb_dc.count == 1
	assert p_mb.chroma.cr_dc.count == 1
	entropy.end_macroblock(true)!
	assert entropy.bits.pos == 54
}

fn cabac_i16_decode_planes(track Track, samples []Sample, fixture CabacI16Fixture) ![]u8 {
	mut decoder := new_avc_decoder(track)!
	cabac_i16_verify_syntax(decoder, samples, fixture)!
	mut result := []u8{cap: 3 * 384}
	for i, sample in samples {
		frame := decoder.decode(sample)!
		assert frame.pts == sample.pts
		assert frame.timescale == sample.timescale
		delta := if i == 0 { 0 } else { 1 }
		assert frame.y == []u8{len: 256, init: fixture.pixels[0]}
		assert frame.cb == []u8{len: 64, init: u8(int(fixture.pixels[1]) + delta)}
		assert frame.cr == []u8{len: 64, init: u8(int(fixture.pixels[2]) - delta)}
		result << frame.y
		result << frame.cb
		result << frame.cr
	}
	return result
}

fn test_cabac_i16_native_idr_and_chroma_dc_p_reference() ! {
	for fixture in cabac_i16_fixtures {
		track, samples := cabac_i16_samples(fixture)!
		assert cabac_i16_decode_planes(track, samples, fixture)!.len == 3 * 384
	}
}

fn test_cabac_i16_generated_fmp4_matches_ffmpeg() ! {
	dir := os.getenv('NICO_AVC_CABAC_I16_TESTDATA')
	if dir == '' {
		return
	}
	for fixture in cabac_i16_fixtures {
		data := os.read_bytes(os.join_path(dir, fixture.name + '.mp4'))!
		moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
		assert moofs.len == 3
		init := parse_init(data[..moofs[0].start])!
		samples := demux_fragment(init, data[moofs[0].start..])!
		embedded_track, embedded := cabac_i16_samples(fixture)!
		assert init.tracks[0].config == embedded_track.config
		assert samples.len == embedded.len
		for i, sample in samples {
			assert sample.data == embedded[i].data
		}
		expected := os.read_bytes(os.join_path(dir, fixture.name + '.yuv'))!
		assert cabac_i16_decode_planes(init.tracks[0], samples, fixture)! == expected
	}
}

fn test_cabac_i16_rejects_truncation_and_bad_trailing_alignment() ! {
	track, samples := cabac_i16_samples(cabac_i16_fixtures[1])!
	mut decoder := new_avc_decoder(track)!
	decoder.decode(samples[0])!
	// Deliberate truncation with a matching length field reaches CABAC.
	for length in 5 .. samples[0].data.len {
		mut short := samples[0].data[..length].clone()
		binary.big_endian_put_u32(mut short, u32(length - 4))
		if _ := decoder.decode(Sample{ ...samples[0], data: short }) {
			assert false, 'accepted a truncated compressed IDR'
		}
	}
	p1 := decoder.decode(samples[1])!
	mut padding := samples[2].data.clone()
	padding[padding.len - 1] = 0xc1 // Exact native skip tail, invalid after the stop.
	if _ := decoder.decode(Sample{ ...samples[2], data: padding }) {
		assert false, 'accepted nonzero CABAC alignment'
	} else {
		assert err.msg() == 'nonzero codec alignment padding'
	}
	p2 := decoder.decode(samples[2])!
	assert p2.y == p1.y
	assert p2.cb == p1.cb
	assert p2.cr == p1.cr
}

struct CabacAcFixture {
	name              string
	width             int
	height            int
	config            string
	idr               string
	digest            string
	motion_p          string
	motion_yuv_digest string
}

// Native x264 slices and reference pixel digests from avc_cabac_ac/generate.py.
const cabac_ac_fixtures = [
	CabacAcFixture{
		name:   'single'
		width:  16
		height: 16
		config: '0164000affe100156764000aacb4f42000000300200000030141e244d401000668ee06cb22c0fdf8f800'
		idr:    '658884affc214ecba01de41c38d4da21d9f1ef053a372e34ab3133a7ffab8bbc0fad'
		digest: '1ad2216ec85196e2cbb010bc263142be89818e5d725fc1d412abd43acd777f91'
	},
	CabacAcFixture{
		name:              'left'
		width:             32
		height:            16
		config:            '0164000affe100156764000aacb45d080000030008000003005078913501000668ee06cb22c0fdf8f800'
		idr:               '658884affc214ecbf3a2c1307472b3e979f5be8ce81041232b29d8b5fee615b69604f2162327d36de5f0974e1212f1b4adf2b46eeba62a4a71839ddc7c5ecb4f32f17147fe6f95f7'
		digest:            'bba6c2832facc997b03d9edc03aeb420b2a0310ca8ada6432bdd2284dbe79cff'
		motion_p:          '419a235f54b93897a851e6862fef55479a85974a5e9df27040e307ec14e67ef488b12ab090512649126cc589a5324c4fa1e8f50b17a71982a425977580d1decf3f1c'
		motion_yuv_digest: '700f2046d420c44bcf549ff89a29c8371b97ff539beb0652c83e2201f0edaa9b'
	},
	CabacAcFixture{
		name:              'top'
		width:             16
		height:            32
		config:            '0164000affe100156764000aacb4ad080000030008000003005078913501000668ee06cb22c0fdf8f800'
		idr:               '658884affc214ecba01de41c38d4da21d9f1ef053a372e34ab3133a7ffab8bbc0f6bdcbe12857c9e7b5e6af0703097937c406958c0576987ee532820e4ef'
		digest:            '696622f69535cef185044ae258c02c5fefd00199893e7fc47bae410439c0c103'
		motion_p:          '419a235f69ff8e97e2a638930bfbd551e6a165d297a77c9c1038c1fb05399fbd222c4aac2414499244c6738cac4c92d3fcc2c4656ce5013033129beb093477b3cfc7'
		motion_yuv_digest: '6bd07830dcedf391e044b855282069c785526d3d482f10448a7ef6e2441cf8ca'
	},
]!

fn (f CabacAcFixture) samples(motion bool) !(Track, []Sample) {
	track := Track{
		id:        1
		codec:     .avc
		timescale: 1200000
		config:    hex.decode(f.config)!
	}
	skip := if f.width * f.height == 256 { 'fec0' } else { 'fe60' }
	p := if motion { f.motion_p } else { '419a235f' + skip }
	mut samples := []Sample{cap: 3}
	for i, raw in [f.idr, p, '419a435f' + skip] {
		samples << Sample{
			track_id:  track.id
			data:      cabac_i16_length_prefixed(raw)!
			dts:       i64(240000 * i)
			pts:       i64(240000 * i)
			duration:  240000
			timescale: track.timescale
			sync:      i == 0
		}
	}
	return track, samples
}

fn cabac_ac_verify_native_syntax(track Track, samples []Sample, fixture CabacAcFixture,
	motion bool) ! {
	decoder := new_avc_decoder(track)!
	count := fixture.width * fixture.height / 256
	idr := avc_sample_nal(samples[0], decoder.length_size)!
	mut header := avc_cabac_vcl_reader(idr)!
	slice := avc_slice_header(mut header, decoder.sps, decoder.pps)!
	assert slice.qp == 20
	mut entropy := avc_cabac_start(header, avc_cabac_single_slice_budget(idr.len, count)!)!
	mut models := avc_cabac_i_models(slice.qp)
	mut i_state := AvcCabacIState{}
	for i in 0 .. count {
		assert models.bin(mut entropy, 3 + i)! == 1
		assert entropy.terminate()! == 0
		mb := avc_cabac_i16_macroblock(mut entropy, mut models, AvcCabacINeighbors{
			left:  if fixture.width == 32 { i_state } else { AvcCabacIState{} }
			above: if fixture.height == 32 { i_state } else { AvcCabacIState{} }
		}, 0, false)!
		mode := if i == 1 && fixture.height == 32 {
			AvcPrediction.vertical
		} else {
			AvcPrediction.dc
		}
		assert mb.luma_mode == mode
		assert mb.luma_dc.count > 0 && mb.luma_ac.flags != 0
		assert mb.chroma.cb_ac.flags != 0 && mb.chroma.cr_ac.flags != 0
		i_state = mb.state()
		entropy.end_macroblock(i + 1 == count)!
	}

	p := avc_sample_nal(samples[1], decoder.length_size)!
	mut p_header := avc_cabac_vcl_reader(p)!
	p_slice := avc_p_header(mut p_header, decoder.sps, decoder.pps, 1)!
	qp := p_slice.qp
	mut p_entropy := avc_cabac_start(p_header, avc_cabac_single_slice_budget(p.len, count)!)!
	mut p_models := avc_cabac_p_models(qp)
	mut p_state := AvcCabacPState{}
	mut deltas := avc_motion_grid(fixture.width / 16, fixture.height / 16)
	for i in 0 .. count {
		mb := avc_cabac_p_macroblock(mut p_entropy, mut p_models, decoder.pps.transform8x8,
			AvcCabacPNeighbors{
			left:  if fixture.width == 32 { p_state } else { AvcCabacPState{} }
			above: if fixture.height == 32 { p_state } else { AvcCabacPState{} }
		}, 0, i, mut deltas, 1)!
		assert mb.skipped == !motion
		if motion {
			assert mb.pattern == 15 && mb.chroma_pattern == 2
			assert mb.chroma.cb_ac.flags != 0 && mb.chroma.cr_ac.flags != 0
			assert mb.parts[0].mvd.x == if i == 0 && fixture.width == 32 {
				8
			} else {
				0
			}
			assert mb.parts[0].mvd.y == if i == 0 && fixture.height == 32 {
				8
			} else {
				0
			}
		}
		p_state = mb.state()
		p_entropy.end_macroblock(i + 1 == count)!
	}
}

fn test_cabac_ac_native_reference_pixels_and_syntax() ! {
	dir := os.getenv('NICO_AVC_CABAC_AC_TESTDATA')
	for fixture in cabac_ac_fixtures {
		for motion in [false, true] {
			if motion && fixture.motion_p == '' {
				continue
			}
			track, embedded := fixture.samples(motion)!
			cabac_ac_verify_native_syntax(track, embedded, fixture, motion)!
			mut samples := embedded.clone()
			name := fixture.name + if motion { '_motion' } else { '' }
			if dir != '' {
				data := os.read_bytes(os.join_path(dir, name + '.mp4'))!
				moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
				assert moofs.len == 3
				init := parse_init(data[..moofs[0].start])!
				assert init.tracks[0].config == track.config
				samples = demux_fragment(init, data[moofs[0].start..])!
				assert samples.len == embedded.len
				for i, sample in samples {
					assert sample.data == embedded[i].data
				}
			}
			mut decoder := new_avc_decoder(track)!
			mut pixels := []u8{}
			for sample in samples {
				frame := decoder.decode(sample)!
				assert frame.width == fixture.width && frame.height == fixture.height
				assert frame.pts == sample.pts && frame.timescale == sample.timescale
				pixels << frame.y
				pixels << frame.cb
				pixels << frame.cr
			}
			frame_size := fixture.width * fixture.height * 3 / 2
			assert pixels.len == frame_size * 3
			assert (pixels[..frame_size] != pixels[frame_size..2 * frame_size]) == motion
			assert pixels[frame_size..2 * frame_size] == pixels[2 * frame_size..]
			assert sha256.sum(pixels).hex() == if motion {
				fixture.motion_yuv_digest
			} else {
				fixture.digest
			}
			if dir != '' {
				assert pixels == os.read_bytes(os.join_path(dir, name + '.yuv'))!
			}
		}
	}
}

fn test_cabac_ac_wrong_slice_length_preserves_reference() ! {
	// A single-MB P terminates too early in a two-MB picture and vice versa.
	for i in 0 .. 2 {
		track, samples := cabac_ac_fixtures[i].samples(false)!
		_, wrong := cabac_ac_fixtures[1 - i].samples(false)!
		mut decoder := new_avc_decoder(track)!
		idr := decoder.decode(samples[0])!
		if _ := decoder.decode(wrong[1]) {
			assert false, 'accepted CABAC termination at the wrong macroblock'
		} else {
			assert err.msg() == 'High AVC CABAC slice end does not match picture geometry'
		}
		for sample in samples[1..] {
			p := decoder.decode(sample)!
			assert p.y == idr.y && p.cb == idr.cb && p.cr == idr.cr
		}
	}
}

fn test_cabac_ac_bad_padding_does_not_commit_reconstructed_picture() ! {
	fixture := cabac_ac_fixtures[1]
	track, samples := fixture.samples(true)!
	mut decoder := new_avc_decoder(track)!
	idr := decoder.decode(samples[0])!
	mut bad := samples[1].data.clone()
	assert bad.last() & 3 == 0 // Two zero alignment bits after the original stop.
	bad[bad.len - 1] |= 1
	if _ := decoder.decode(Sample{ ...samples[1], data: bad }) {
		assert false, 'accepted nonzero padding after a two-MB residual picture'
	} else {
		assert err.msg() == 'nonzero codec alignment padding'
	}
	p1 := decoder.decode(samples[1])!
	p2 := decoder.decode(samples[2])!
	mut pixels := idr.y.clone()
	pixels << idr.cb
	pixels << idr.cr
	for frame in [p1, p2] {
		pixels << frame.y
		pixels << frame.cb
		pixels << frame.cr
	}
	assert sha256.sum(pixels).hex() == fixture.motion_yuv_digest
}
