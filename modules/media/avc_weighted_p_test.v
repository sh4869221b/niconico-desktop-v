module media

import encoding.binary
import os

fn test_avc_weighted_p_validates_pps_flags() ! {
	// PPS through both reference defaults; then PPS from pic_init_qp to stop bit.
	prefix := '1110111'
	suffix := '1111001'
	for bipred in ['00', '01', '10'] {
		pps := avc_pps(avc_weighted_test_bits('01101000' + prefix + '1' + bipred + suffix).data,
			Sps{}, true)!
		assert pps.weighted_pred
	}
	if _ := avc_pps(avc_weighted_test_bits('01101000' + prefix + '111' + suffix).data,
		Sps{}, true)
	{
		assert false, 'accepted reserved weighted_bipred_idc'
	} else {
		assert err.msg() == 'unsupported AVC weighted prediction flags'
	}
	if _ := avc_pps(avc_weighted_test_bits('011010001100111' + '100' + suffix).data,
		Sps{}, false)
	{
		assert false, 'accepted weighted Baseline PPS'
	} else {
		assert err.msg() == 'unsupported AVC weighted prediction flags'
	}
}

fn test_avc_weighted_p_checks_table_ranges_and_truncation() ! {
	mut inferred := avc_weighted_test_bits('0001000000100000') // denom 7, 7; flags 0, 0
	table := avc_pred_weight_table(mut inferred, 1)!
	assert table.entries[0] == AvcPredWeights{
		y:  AvcPredWeight{7, 128, 0}
		cb: AvcPredWeight{7, 128, 0}
		cr: AvcPredWeight{7, 128, 0}
	}
	assert inferred.pos == 16
	// Luma denominator 7, explicit -128 and +127, chroma denominator 0 and default weights.
	mut limits := avc_weighted_test_bits('000100011000000001000000010000000111111100')
	limit_table := avc_pred_weight_table(mut limits, 1)!
	assert limit_table.entries[0] == AvcPredWeights{y: AvcPredWeight{7, -128, 127}}
	for bits in ['0001001100', '1000100100'] { // either denominator is 8
		mut invalid := avc_weighted_test_bits(bits)
		if _ := avc_pred_weight_table(mut invalid, 1) {
			assert false, 'accepted denominator 8'
		} else {
			assert err.msg() == 'invalid AVC prediction weight denominator'
		}
	}
	for value in ['00000000100000000', '00000000100000011'] { // se(128), se(-129)
		for bits in ['111' + value + '10', '1111' + value + '0', '1101111' + value] {
			mut invalid := avc_weighted_test_bits(bits)
			if _ := avc_pred_weight_table(mut invalid, 1) {
				assert false, 'accepted out-of-range signed weight or offset'
			} else {
				assert err.msg() == 'invalid signed AVC prediction weight or offset'
			}
		}
	}
	mut truncated := avc_weighted_test_bits('01101111') // first bit ignored. Cr offset is absent.
	truncated.pos = 1
	if _ := avc_pred_weight_table(mut truncated, 1) {
		assert false, 'accepted a truncated Cr offset'
	} else {
		assert err.msg() == 'truncated or invalid codec bit field'
	}
}

fn test_avc_weighted_p_signed_rounding_clipping_and_partition_geometry() {
	mut y := avc_plane(1, 1, 16)
	mut cb := avc_plane(1, 1, 8)
	mut cr := avc_plane(1, 1, 8)
	y.pixels[136] = 3
	y.pixels[137] = 2
	cb.pixels[36] = 250
	cr.pixels[36] = 20
	weights := AvcPredWeights{AvcPredWeight{2, -3, 20}, AvcPredWeight{0, 2, 0}, AvcPredWeight{0, -2, 0}}
	weights.apply(AvcPartition{8, 8, 4, 8}, mut y, mut cb, mut cr)
	assert y.pixels[136..140] == [u8(18), 19, 20, 20]
	assert y.pixels[135] == 0 && y.pixels[140] == 0 && y.pixels[120] == 0
	assert cb.pixels[36] == 255 && cb.pixels[37] == 0
	assert cr.pixels[36] == 0
}

fn avc_weighted_test_bits(pattern string) Bits {
	mut data := []u8{len: (pattern.len + 7) / 8}
	for i, bit in pattern {
		if bit == `1` {
			data[i / 8] |= u8(1) << (7 - i % 8)
		}
	}
	return Bits{
		data: data
	}
}

fn avc_weighted_test_load(dir string, name string) !(Track, []Sample) {
	data := os.read_bytes(os.join_path(dir, name + '.mp4'))!
	moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
	assert moofs.len == 3
	init := parse_init(data[..moofs[0].start])!
	views := demux_fragment(init, data[moofs[0].start..])!
	assert views.len == 3
	return init.tracks[0], views.map(Sample{ ...it, data: it.data.clone() })
}

fn avc_weighted_test_reject(mut decoder AvcDecoder, sample Sample, expected string) ! {
	before := decoder.reference or { return error('missing reference before rejected P') }
	if _ := decoder.decode(sample) {
		assert false, 'accepted an invalid weighted P sequence'
	} else {
		assert err.msg() == expected
	}
	after := decoder.reference or { return error('lost reference after rejected P') }
	assert before == after
}

fn avc_weighted_test_compare(frame VideoFrame, pixels []u8, height int) {
	assert frame.width == 640 && frame.height == height
	y_len := 640 * height
	cb_end := y_len + y_len / 4
	assert frame.y == pixels[..y_len]
	assert frame.cb == pixels[y_len..cb_end]
	assert frame.cr == pixels[cb_end..]
}

fn avc_weighted_test_picture(mut decoder AvcDecoder, sample Sample, visible []u8, coded []u8) ! {
	out := decoder.decode(sample)!
	assert out.pts == sample.pts && out.timescale == sample.timescale
	avc_weighted_test_compare(out, visible, 360)
	reference := decoder.reference or { return error('missing reconstructed reference') }
	avc_weighted_test_compare(reference.frames[0], coded, 368)
}

fn avc_weighted_test_syntax(decoder AvcDecoder, sample Sample, frame u32, expected_qp int,
	expected_weights AvcPredWeights, pan bool) ! {
	nal := avc_sample_nal(sample, decoder.length_size)!
	mut header := avc_cabac_vcl_reader(nal)!
	p_slice := avc_p_header(mut header, decoder.sps, decoder.pps, frame)!
	qp := p_slice.qp
	filter := p_slice.deblock
	weights := p_slice.weights.entries[0]
	assert qp == expected_qp && filter == AvcDeblock{true, 0, 0}
	assert weights == expected_weights
	mut entropy := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, 920)!)!
	mut models := avc_cabac_p_models(qp)
	mut deltas := avc_motion_grid(40, 23)
	mut states := []AvcCabacPState{len: 920}
	mut previous_delta := 0
	mut non_skip := 0
	mut residual_mbs := 0
	for pos in 0 .. 920 {
		left := if pos % 40 > 0 { states[pos - 1] } else { AvcCabacPState{} }
		above := if pos >= 40 { states[pos - 40] } else { AvcCabacPState{} }
		mb := avc_cabac_p_macroblock(mut entropy, mut models, decoder.pps.transform8x8,
			AvcCabacPNeighbors{left, above}, previous_delta, pos, mut deltas, 1)!
		if !mb.skipped {
			assert pan && mb.mb_type == 0 && mb.intra_kind == .none
			non_skip++
		}
		if mb.pattern != 0 {
			assert pos == 625 && mb.pattern == 15 && mb.transform8x8
			for group in mb.luma8 {
				assert group.any(it != 0)
			}
			residual_mbs++
		}
		states[pos] = mb.state()
		previous_delta = mb.qp_delta
		entropy.end_macroblock(pos + 1 == 920)!
	}
	assert non_skip == if pan {
		63
	} else {
		0
	}
	assert residual_mbs == int(pan)
}

fn test_avc_weighted_p_native_360p_matches_ffmpeg() ! {
	dir := os.getenv('NICO_AVC_CABAC_WEIGHTED_P_TESTDATA')
	if dir == '' {
		return
	}
	gain := AvcPredWeights{AvcPredWeight{3, 7, 4}, AvcPredWeight{3, 7, 16}, AvcPredWeight{3, 9, -16}}
	cases := {
		'luma_fade':      AvcPredWeights{
			y: AvcPredWeight{0, 1, 12}
		}
		'color_fade':     AvcPredWeights{AvcPredWeight{0, 1, 12}, AvcPredWeight{0, 1, 8}, AvcPredWeight{0, 1, -10}}
		'color_gain':     gain
		'color_gain_pan': gain
	}
	for name, expected in cases {
		track, samples := avc_weighted_test_load(dir, name)!
		mut decoder := new_avc_decoder(track)!
		assert decoder.pps.weighted_pred
		visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
		coded := os.read_bytes(os.join_path(dir, name + '_coded.yuv'))!
		size, coded_size := 345600, 353280
		assert visible.len == 3 * size && coded.len == 3 * coded_size
		assert visible[..size] != visible[size..2 * size]
		assert visible[size..2 * size] == visible[2 * size..]
		assert coded[coded_size..2 * coded_size] == coded[2 * coded_size..]
		avc_weighted_test_syntax(decoder, samples[1], 1, 18, expected, name == 'color_gain_pan')!
		avc_weighted_test_syntax(decoder, samples[2], 2, 31, AvcPredWeights{}, false)!
		for i, sample in samples {
			if i == 1 {
				// Replace the P syntax with a test header whose luma denominator is 8.
				mut bad := [u8(0), 0, 0, 0, 0x41]
				bad << avc_weighted_test_bits('1001101000100' + '00010011').data
				binary.big_endian_put_u32(mut bad, u32(bad.len - 4))
				avc_weighted_test_reject(mut decoder, Sample{ ...sample, data: bad },
					'invalid AVC prediction weight denominator')!
			}
			avc_weighted_test_picture(mut decoder, sample, visible[i * size..(i + 1) * size],
				coded[i * coded_size..(i + 1) * coded_size])!
		}
	}
}

fn test_avc_weighted_p_keeps_strict_tail_and_default_stream_gates() ! {
	dir := os.getenv('NICO_AVC_CABAC_WEIGHTED_P_TESTDATA')
	if dir == '' {
		return
	}
	track, valid := avc_weighted_test_load(dir, 'color_gain_shifted')!
	bad_track, native_tail := avc_weighted_test_load(dir, 'color_gain_tail')!
	assert track.config == bad_track.config && valid[1].data == native_tail[1].data
	good := valid[2].data
	bad := native_tail[2].data
	assert good.len == 18 && good.len == bad.len
	assert good[..good.len - 1] == bad[..bad.len - 1]
	assert good.last() == 0x2e && bad.last() == 0x2f
	mut decoder := new_avc_decoder(track)!
	visible := os.read_bytes(os.join_path(dir, 'color_gain_shifted.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'color_gain_shifted_coded.yuv'))!
	size, coded_size := 345600, 353280
	for i, sample in valid {
		if i == 2 {
			avc_weighted_test_reject(mut decoder, native_tail[2], 'nonzero codec alignment padding')!
		}
		avc_weighted_test_picture(mut decoder, sample, visible[i * size..(i + 1) * size],
			coded[i * coded_size..(i + 1) * coded_size])!
	}
	default_mp4 := os.read_bytes(os.join_path(dir, 'default_x264.mp4'))!
	first_moof := boxes(default_mp4, 0, default_mp4.len)!.filter(it.kind == 'moof')[0].start
	init := parse_init(default_mp4[..first_moof])!
	mut default_decoder := new_avc_decoder(init.tracks[0])!
	assert default_decoder.sps.poc_bits > 0 && default_decoder.sps.max_refs == 4
	assert default_decoder.pps.l0_default == 2 && default_decoder.pps.weighted_pred
	default_samples := demux_fragment(init, default_mp4[first_moof..])!
	if _ := default_decoder.decode(default_samples[0]) {
		assert false, 'accepted nonzero default x264 CABAC padding in strict mode'
	} else {
		assert err.msg() == 'nonzero codec alignment padding'
	}
	assert default_decoder.reference == none
}
