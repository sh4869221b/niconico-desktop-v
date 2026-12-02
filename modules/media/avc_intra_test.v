module media

import os
import encoding.binary

fn intra_fixture(name string) !(Track, Sample, string) {
	configured := os.getenv('NICO_AVC_TESTDATA')
	fixture_dir := if configured == '' {
		os.join_path(os.dir(@FILE), 'testdata', 'avc_intra')
	} else {
		configured
	}
	data := os.read_bytes(os.join_path(fixture_dir, name + '.mp4'))!
	moof := child(boxes(data, 0, data.len)!, 'moof')!
	init := parse_init(data[..moof.start])!
	samples := demux_fragment(init, data[moof.start..])!
	if init.tracks.len != 1 || samples.len != 1 {
		return error('expected one AVC reference track and sample')
	}
	return init.tracks[0], samples[0], os.join_path(fixture_dir, name + '.yuv')
}

fn test_intra_avc_matches_external_yuv() ! {
	for name in ['half-16x16-24', 'gradient-32x32-36', 'hard-32x32-18', 'hard-64x48-42'] {
		track, sample, expected_path := intra_fixture(name)!
		decoded := decode_avc(track, sample)!
		mut yuv := decoded.y.clone()
		yuv << decoded.cb
		yuv << decoded.cr
		expected := os.read_bytes(expected_path)!
		assert yuv == expected, name
		assert decoded.pts == sample.pts
		assert decoded.timescale == sample.timescale
	}
}

fn test_intra_avc_rejects_unsupported_macroblock() ! {
	track, sample, _ := intra_fixture('gradient-32x32-24')!
	if _ := decode_avc(track, sample) {
		assert false, 'unexpectedly accepted I_NxN'
	} else {
		assert err.msg() == 'unsupported AVC macroblock type or compressed picture size'
	}
}

fn test_intra_avc_rejects_truncated_sample_and_sample_budget() ! {
	track, sample, _ := intra_fixture('hard-32x32-18')!
	for size in 4 .. sample.data.len {
		mut data := sample.data[..size].clone()
		// Adjust the length so the tested code reaches inside the slice.
		binary.big_endian_put_u32(mut data, u32(size - 4))
		if _ := decode_avc(track, Sample{ ...sample, data: data }) {
			assert false, 'unexpectedly accepted a prefix of length ${size}'
		}
	}
	large := []u8{len: max_avc_sample + 1}
	if _ := decode_avc(track, Sample{ ...sample, data: large }) {
		assert false, 'unexpectedly accepted an over-budget sample'
	}
}

fn intra_test_bits(pattern string) Bits {
	mut data := []u8{len: (pattern.len + 7) / 8}
	for index, bit in pattern {
		if bit == `1` {
			data[index / 8] |= u8(1) << (7 - index % 8)
		}
	}
	return Bits{
		data: data
	}
}

fn test_intra_avc_rejects_cavlc_bounds_and_invalid_prediction() {
	mut prefix := intra_test_bits('00000000000000001')
	if _ := avc_level(mut prefix, 0, true) {
		assert false, 'unexpectedly accepted level_prefix 16'
	}
	mut count := intra_test_bits('111111') // nC >= 8, TotalCoeff=16, TrailingOnes=3
	if _ := avc_residual(mut count, 15, 8) {
		assert false, 'unexpectedly accepted 16 AC coefficients'
	}
	mut zeros := intra_test_bits('01' + '0' + '000000001') // TotalCoeff=1, TotalZeros=15
	if _ := avc_residual(mut zeros, 15, 0) {
		assert false, 'unexpectedly accepted 15 zeros plus an AC coefficient'
	}
	mut run := intra_test_bits('001' + '00' + '0011' + '00001') // zerosLeft=7, run=8
	if _ := avc_residual(mut run, 16, 0) {
		assert false, 'unexpectedly accepted run_before exceeding zerosLeft'
	}
	if _ := avc_predict([]u8{len: 256}, 0, 0, 16, 16, .vertical) {
		assert false, 'unexpectedly used an unavailable upper edge'
	}
	mut coeffs := [16]int{}
	for invalid in [-2000, 2000] {
		coeffs[1] = invalid
		if _ := avc_inverse_residual(coeffs, 0, 51) {
			assert false, 'unexpectedly accepted an out-of-range scaled coefficient'
		}
	}
}

fn test_intra_avc_mixed_pcm_and_compressed() ! {
	avcc := [u8(1), 66, 0, 10, 255, 225, 0, 7, 0x67, 0x42, 0, 0x0a, 0xda, 0x2e, 0x40, 1, 0, 4,
		0x68, 0xce, 0x3c, 0x80]
	mut rbsp := [u8(0xb8), 0x4a, 0x0d, 0x00]
	rbsp << []u8{len: 256, init: 140}
	rbsp << []u8{len: 64, init: 96}
	rbsp << []u8{len: 64, init: 164}
	// I_16x16 horizontal, chroma DC, qp_delta=0, nC=16 empty token, stop.
	rbsp << [u8(0x78), 0x70]
	mut data := []u8{len: 4}
	binary.big_endian_put_u32(mut data, u32(rbsp.len + 1))
	data << u8(0x65)
	data << rbsp
	frame := decode_avc(Track{ id: 1, timescale: 90000, config: avcc }, Sample{
		track_id:  1
		timescale: 90000
		data:      data
		sync:      true
	})!
	assert frame.width == 32
	assert frame.height == 16
	assert frame.y == []u8{len: 512, init: 140}
	assert frame.cb == []u8{len: 128, init: 96}
	assert frame.cr == []u8{len: 128, init: 164}
}

fn test_intra_avc_qp_wrap() ! {
	mut y := avc_plane(1, 1, 16)
	mut cb := avc_plane(1, 1, 8)
	mut cr := avc_plane(1, 1, 8)
	// chroma DC, signed delta, then an empty luma DC token.
	mut minus_one := intra_test_bits('1' + '011' + '1')
	assert avc_intra16(mut minus_one, 3, 0, 0, 0, 0, mut y, mut cb, mut cr)! == 51
	mut plus_one := intra_test_bits('1' + '010' + '1')
	assert avc_intra16(mut plus_one, 3, 0, 0, 0, 51, mut y, mut cb, mut cr)! == 0
}
