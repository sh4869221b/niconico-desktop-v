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
	for name in ['half-16x16-24', 'gradient-32x32-36', 'hard-32x32-18', 'hard-64x48-42',
		'gradient-32x32-24', 'directions-96x96-24'] {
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

struct DeblockFixture {
	name    string
	changed [3]int
}

fn altered_samples(filtered []u8, unfiltered []u8) int {
	mut changed := 0
	for i, sample in filtered {
		if sample != unfiltered[i] {
			changed++
		}
	}
	return changed
}

fn test_avc_deblocks_reference_frames() ! {
	for fixture in [
		DeblockFixture{
			name:    'deblock-32x32-24'
			changed: [562, 103, 112]!
		},
		DeblockFixture{
			name:    'deblock-inner-16x16-30'
			changed: [203, 26, 26]!
		},
		DeblockFixture{
			name:    'deblock-plateau-32x32-34'
			changed: [342, 59, 59]!
		},
		DeblockFixture{
			name:    'deblock-tilt-48x32-27'
			changed: [1214, 224, 224]!
		},
		DeblockFixture{
			name:    'deblock-reverse-32x48-36'
			changed: [1159, 158, 153]!
		},
	] {
		track, sample, reference := intra_fixture(fixture.name)!
		out := decode_avc(track, sample)!
		mut yuv := out.y.clone()
		yuv << out.cb
		yuv << out.cr
		assert yuv == os.read_bytes(reference)!, fixture.name
		control_path := os.join_path(os.dir(reference), fixture.name + '.unfiltered.yuv')
		control := os.read_bytes(control_path)!
		assert control.len == yuv.len
		cb_start := out.y.len
		cr_start := cb_start + out.cb.len
		assert altered_samples(out.y, control[..cb_start]) == fixture.changed[0], fixture.name
		assert altered_samples(out.cb, control[cb_start..cr_start]) == fixture.changed[1], fixture.name
		assert altered_samples(out.cr, control[cr_start..]) == fixture.changed[2], fixture.name
		assert out.pts == sample.pts
		assert out.timescale == sample.timescale
	}
}

fn test_avc_deblock_filters_luma_and_chroma_edges() {
	input := [u8(100), 100, 100, 100, 104, 104, 104, 104]
	mut luma := input.clone()
	avc_deblock_line(mut luma, 4, 1, 50, 11, 4, false, false)
	assert luma == [u8(100), 100, 101, 102, 102, 103, 104, 104]
	luma = input.clone()
	avc_deblock_line(mut luma, 4, 1, 50, 11, 4, true, false)
	assert luma == [u8(100), 101, 101, 102, 103, 103, 104, 104]
	mut chroma := input.clone()
	avc_deblock_line(mut chroma, 4, 1, 50, 11, 4, false, true)
	assert chroma == [u8(100), 100, 100, 102, 102, 104, 104, 104]
	chroma = input.clone()
	avc_deblock_line(mut chroma, 4, 1, 50, 11, 4, true, true)
	assert chroma == [u8(100), 100, 100, 101, 103, 104, 104, 104]
	mut at_threshold := input.clone()
	avc_deblock_line(mut at_threshold, 4, 1, 4, 11, 4, true, false)
	assert at_threshold == input // The threshold comparisons are strict.
}

fn test_intra_avc_rejects_truncated_sample_and_sample_budget() ! {
	for name in ['hard-32x32-18', 'gradient-32x32-24'] {
		track, sample, _ := intra_fixture(name)!
		for size in 4 .. sample.data.len {
			mut data := sample.data[..size].clone()
			// Adjust the length so the tested code reaches inside the slice.
			binary.big_endian_put_u32(mut data, u32(size - 4))
			if _ := decode_avc(track, Sample{ ...sample, data: data }) {
				assert false, 'unexpectedly accepted a prefix of length ${size} for ${name}'
			}
		}
		large := []u8{len: max_avc_sample + 1}
		if _ := decode_avc(track, Sample{ ...sample, data: large }) {
			assert false, 'unexpectedly accepted an over-budget sample'
		}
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

fn test_avc_deblock_header_semantics() ! {
	mut inferred := Bits{}
	assert avc_deblock_header(mut inferred, false)! == AvcDeblock{
		enabled: true
	}
	assert inferred.pos == 0
	mut disabled := intra_test_bits('010')
	assert avc_deblock_header(mut disabled, true)! == AvcDeblock{}
	assert disabled.pos == 3

	// Both idc=0 and idc=2 use the same offsets within one slice.
	for idc in ['1', '011'] {
		mut r := intra_test_bits(idc + '0001100' + '0001101')
		filter := avc_deblock_header(mut r, true)!
		assert filter == AvcDeblock{
			enabled:  true
			offset_a: 12
			offset_b: -12
		}
	}
	for code in ['00100', '1' + '0001110' + '1', '1' + '1' + '0001111'] {
		mut r := intra_test_bits(code)
		if _ := avc_deblock_header(mut r, true) {
			assert false, 'unexpectedly accepted invalid deblock idc or offset'
		}
	}
	mut truncated := Bits{
		data: [u8(1)]
		pos:  7
	}
	if _ := avc_deblock_header(mut truncated, true) {
		assert false, 'unexpectedly accepted truncated deblock header'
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

fn test_avc_inverse_residual_dc_rounding_and_range() ! {
	mut coeffs := [16]int{}
	// The caller supplies scaled DC separately.
	coeffs[0] = 32768
	for index, dc in [-32768, -33, -32, 0, 31, 32, 32735] {
		expected := [-512, -1, 0, 0, 0, 1, 511][index]
		assert avc_inverse_residual(coeffs, dc, 51)! == [16]int{init: expected}
	}
	for dc in [-32769, 32768] {
		avc_inverse_residual(coeffs, dc, 51) or {
			assert err.msg() == 'AVC transform coefficient exceeds 8-bit profile range'
			continue
		}
		assert false
	}
	for dc in [32736, 32767] {
		avc_inverse_residual(coeffs, dc, 51) or {
			assert err.msg() == 'AVC residual exceeds 8-bit profile range'
			continue
		}
		assert false
	}

	coeffs[1] = 16
	assert avc_inverse_residual(coeffs, 0, 0)! == [3, 2, -2, -3, 3, 2, -2, -3, 3, 2, -2, -3, 3,
		2, -2, -3]!
}

fn test_intra4_all_prediction_modes() ! {
	edges := AvcIntra4Edges{
		top:      [41, 60, 80, 100, 120, 140, 160, 180]!
		left:     [23, 31, 55, 72, 72, 72, 72, 72]!
		corner:   34
		has_top:  true
		has_left: true
	}
	// Independent raster predictions from the equations in H.264 8.3.1.2.1–9.
	expected := [
		[41, 60, 80, 100, 41, 60, 80, 100, 41, 60, 80, 100, 41, 60, 80, 100]!,
		[23, 23, 23, 23, 31, 31, 31, 31, 55, 55, 55, 55, 72, 72, 72, 72]!,
		[58, 58, 58, 58, 58, 58, 58, 58, 58, 58, 58, 58, 58, 58, 58, 58]!,
		[60, 80, 100, 120, 80, 100, 120, 140, 100, 120, 140, 160, 120, 140, 160, 175]!,
		[33, 44, 60, 80, 28, 33, 44, 60, 35, 28, 33, 44, 53, 35, 28, 33]!,
		[38, 51, 70, 90, 33, 44, 60, 80, 28, 38, 51, 70, 35, 33, 44, 60]!,
		[29, 33, 44, 60, 27, 28, 29, 33, 43, 35, 27, 28, 64, 53, 43, 35]!,
		[51, 70, 90, 110, 60, 80, 100, 120, 70, 90, 110, 130, 80, 100, 120, 140]!,
		[27, 35, 43, 53, 43, 53, 64, 68, 64, 68, 72, 72, 72, 72, 72, 72]!,
	]
	for mode, pixels in expected {
		actual := avc_predict4(edges, u8(mode))!
		assert actual == pixels, 'Intra_4x4 prediction mode ${mode}'
	}
	top_only := avc_predict4(AvcIntra4Edges{ ...edges, has_left: false }, avc_intra4_dc)!
	// V 0.5.2 miscompiles direct iteration over the unwrapped fixed array.
	for i in 0 .. top_only.len {
		assert top_only[i] == 70
	}
	left_only := avc_predict4(AvcIntra4Edges{ ...edges, has_top: false }, avc_intra4_dc)!
	for i in 0 .. left_only.len {
		assert left_only[i] == 45
	}
}

fn test_intra4_mode_derivation() ! {
	// A DC entry also represents an I_16x16 or I_PCM neighbor.
	modes := [u8(1), 0, 7, 6, avc_intra4_dc, 7]
	mut bits := intra_test_bits('1')
	assert avc_mode4(mut bits, modes, 1, 0, 3)! == avc_intra4_dc
	bits = intra_test_bits('1')
	assert avc_mode4(mut bits, modes, 0, 1, 3)! == avc_intra4_dc
	bits = intra_test_bits('1')
	assert avc_mode4(mut bits, modes, 1, 1, 3)! == 0
	bits = intra_test_bits('1')
	assert avc_mode4(mut bits, modes, 2, 1, 3)! == avc_intra4_dc
	bits = intra_test_bits('0100') // remainder 4 passes the predicted 0.
	assert avc_mode4(mut bits, modes, 1, 1, 3)! == 5
	bits = intra_test_bits('0001') // remainder 1 precedes the predicted 2.
	assert avc_mode4(mut bits, modes, 1, 0, 3)! == 1
}

fn test_intra4_above_right_availability() {
	stride := 32
	pixels := []u8{len: stride * 32, init: u8(index % 251)}
	for block in [[4, 4, 3]!, [4, 12, 11]!, [12, 4, 7]!, [28, 16, 5]!] {
		edges := avc_edges4(pixels, block[0], block[1], stride, block[2])
		for i in 4 .. 8 {
			assert edges.top[i] == edges.top[3]
		}
	}
	for block in [[0, 4, 2]!, [12, 16, 5]!] {
		edges := avc_edges4(pixels, block[0], block[1], stride, block[2])
		for i in 4 .. 8 {
			assert edges.top[i] == int(pixels[(block[1] - 1) * stride + block[0] + i])
		}
	}
}

fn intra4_picture_at_origin(first_mode string, coded_pattern string) !VideoFrame {
	avcc := [u8(1), 66, 0, 10, 255, 225, 0, 6, 0x67, 0x42, 0, 0x0a, 0xda, 0x79, 1, 0, 4, 0x68,
		0xce, 0x3c, 0x80]
	// IDR header, I_NxN, first mode, 15 predicted modes, chroma DC, CBP, stop.
	rbsp := intra_test_bits('1011100001001010' + '1' + first_mode + '1'.repeat(15) + '1' +
		coded_pattern + '1').data
	mut data := []u8{len: 4}
	binary.big_endian_put_u32(mut data, u32(rbsp.len + 1))
	data << u8(0x65)
	data << rbsp
	return decode_avc(Track{ id: 1, timescale: 90000, config: avcc }, Sample{
		track_id:  1
		timescale: 90000
		data:      data
		sync:      true
	})
}

fn test_intra4_origin_reconstruction_and_rejection() ! {
	frame := intra4_picture_at_origin('1', '00100')! // DC and coded_block_pattern=0.
	assert frame.y == []u8{len: 256, init: 128}
	assert frame.cb == []u8{len: 64, init: 128}
	assert frame.cr == []u8{len: 64, init: 128}

	if _ := intra4_picture_at_origin('0000', '00100') { // Vertical needs top samples.
		assert false, 'unexpectedly used an unavailable edge'
	} else {
		assert err.msg() == 'AVC Intra_4x4 prediction uses an unavailable edge'
	}
	if _ := intra4_picture_at_origin('1', '00000110001') { // codeNum=48 is outside Table 9-4(a).
		assert false, 'unexpectedly accepted coded_block_pattern codeNum 48'
	} else {
		assert err.msg() == 'invalid AVC Intra_4x4 coded block pattern'
	}
}
