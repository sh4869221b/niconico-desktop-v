module media

import encoding.hex
import os
import time

fn test_cabac_context_initialization_clips_qp_and_floors_negative_products() {
	assert avc_cabac_context(20, -15, -8) == AvcCabacContext{
		state_idx: 62
	}
	assert avc_cabac_context(20, -15, 60) == AvcCabacContext{
		state_idx: 15
	}
	assert avc_cabac_context(-28, 127, 26) == AvcCabacContext{
		state_idx: 17
		mps:       1
	}
	assert avc_cabac_context(0, 127, 26) == AvcCabacContext{
		state_idx: 62
		mps:       1
	}
	assert avc_cabac_context(23, 33, 21) == AvcCabacContext{}
	assert avc_cabac_context(23, 33, 22) == AvcCabacContext{
		mps: 1
	}
}

fn test_cabac_qp_delta_unary_signs_contexts_and_bounds() ! {
	// ITU-T Table 9-3 unary lengths 0,1,2,0,49,52,2. The independent
	// arithmetic interval is packed MSB-first; 58 bits are consumed.
	mut entropy := avc_cabac_start(Bits{ data: hex.decode('c7f8800a8c716800')! }, 120)!
	mut models := avc_cabac_p_models(20)
	mut previous := 0
	mut qp := 20
	for i, delta in [0, 1, -1, 0, 25, -26, -1]! {
		previous = models.qp_delta(mut entropy, previous)!
		assert previous == delta
		qp = avc_qp_after_delta(qp, delta)
		assert qp == [20, 21, 20, 20, 45, 19, 18]![i]
	}
	assert entropy.bits.pos == 58
	assert avc_qp_after_delta(51, 1) == 0
	assert avc_qp_after_delta(0, -1) == 51

	// Length 51 would be +26, and 53 leading ones exceed the largest code.
	for data in ['f700094800', 'f700089800'] {
		mut invalid := avc_cabac_start(Bits{ data: hex.decode(data)! }, 60)!
		mut probs := avc_cabac_i_models(20)
		if _ := probs.qp_delta(mut invalid, 0) {
			assert false, 'accepted an invalid CABAC macroblock QP delta'
		} else {
			assert err.msg() == 'invalid AVC macroblock QP delta'
		}
		assert invalid.bins_left == if data == 'f700094800' {
			8
		} else {
			7
		}
	}
	mut short := avc_cabac_start(Bits{ data: hex.decode('f70008f0')! }, 60)!
	mut probs := avc_cabac_p_models(20)
	if _ := probs.qp_delta(mut short, 0) {
		assert false, 'accepted a truncated CABAC macroblock QP delta'
	}
}

fn test_cabac_skip_context_uses_available_non_skip_neighbors() ! {
	mut skip := avc_cabac_skip_contexts(.p, 0, 24)!
	assert skip.models == [
		AvcCabacContext{
			state_idx: 3
			mps:       1
		},
		AvcCabacContext{
			state_idx: 27
		},
		AvcCabacContext{
			state_idx: 32
		},
	]!
	mut a := avc_cabac_start(Bits{ data: [u8(0), 0] }, 4)!
	assert skip.read(mut a, false, false)!
	assert !skip.read(mut a, true, false)!
	assert !skip.read(mut a, false, true)!
	assert !skip.read(mut a, true, true)!
	assert skip.models[0].state_idx == 4
	assert skip.models[1].state_idx == 29
	assert skip.models[2].state_idx == 33
	if _ := avc_cabac_skip_contexts(.b, 3, 24) {
		assert false, 'accepted an out-of-range cabac_init_idc'
	}
}

fn test_cabac_alignment_offset_and_input_budget() ! {
	for header_pos in 1 .. 9 {
		header := Bits{
			data: [u8(0xff), 0, 0]
			pos:  header_pos
		}
		a := avc_cabac_start(header, 1)!
		assert a.bits.pos == 17
		assert a.range == 510
		assert a.offset == 0
		assert header.pos == header_pos
	}
	if _ := avc_cabac_start(Bits{ data: [u8(0xfe), 0, 0], pos: 1 }, 1) {
		assert false, 'accepted a zero CABAC alignment bit'
	} else {
		assert err.msg() == 'invalid AVC CABAC alignment bits'
	}
	for second in [u8(0x00), 0x80] {
		if _ := avc_cabac_start(Bits{ data: [u8(0xff), second] }, 1) {
			assert false, 'accepted forbidden offset 510 or 511'
		} else {
			assert err.msg() == 'invalid AVC CABAC initial offset'
		}
	}
	if _ := avc_cabac_start(Bits{ data: [u8(0)] }, 1) {
		assert false, 'accepted truncated nine-bit initialization'
	}
	assert avc_cabac_single_slice_budget(6, 1)! == 160
	assert avc_cabac_single_slice_budget(max_avc_sample, max_macroblocks)! == avc_cabac_max_bins
	for limit in [0, avc_cabac_max_bins + 1] {
		if _ := avc_cabac_start(Bits{ data: [u8(0), 0] }, limit) {
			assert false, 'accepted an invalid bin budget'
		}
	}
	for bad_geometry in [0, max_macroblocks + 1] {
		if _ := avc_cabac_single_slice_budget(6, bad_geometry) {
			assert false, 'accepted a picture size outside the bin budget policy'
		}
	}
}

fn test_cabac_dense_idr_budget_is_bounded_by_input_geometry_and_engine_limit() ! {
	assert avc_cabac_idr_budget(143227, 920, false)! == 1616074
	assert avc_cabac_idr_budget(143227, 920, true)! == 2761890
	assert avc_cabac_idr_budget(247987, 920, true)! == 4617674
	assert avc_cabac_idr_budget(283601, 920, true)! == 4997557
	assert avc_cabac_idr_budget(383, 1, true)! == avc_cabac_single_slice_budget(383, 1)!
	assert avc_cabac_idr_budget(max_avc_sample, max_macroblocks, true)! == avc_cabac_max_bins
	if _ := avc_cabac_idr_budget(max_avc_sample + 1, 920, true) {
		assert false, 'accepted input over the NAL byte limit'
	}
	if _ := avc_cabac_idr_budget(16, max_macroblocks + 1, true) {
		assert false, 'accepted dimensions over the engine limit'
	}
}

fn test_cabac_regular_lps_equality_and_bypass() ! {
	// offset=270 equals the MPS split at 510-240. Bit 9 is 1.
	mut a := avc_cabac_start(Bits{ data: [u8(0x87), 0x40] }, 3)!
	mut context := AvcCabacContext{}
	assert a.regular(mut context)! == 1
	assert context == AvcCabacContext{
		mps: 1
	}
	assert a.range == 480
	assert a.offset == 1
	assert a.bits.pos == 10
	assert a.bypass()! == 0
	assert a.offset == 2
	assert a.bits.pos == 11
	assert a.terminate()! == 0
	assert a.range == 478
	assert a.bits.pos == 11

	// offset=269 falls just below that split and does not read a bit.
	mut mps := avc_cabac_start(Bits{ data: [u8(0x86), 0x80] }, 1)!
	assert mps.regular(mut context)! == 1
	assert context == AvcCabacContext{
		state_idx: 1
		mps:       1
	}
	assert mps.range == 270
	assert mps.offset == 269
	assert mps.bits.pos == 9

	// A bypass decision at equality emits one and subtracts the interval.
	mut bypass := avc_cabac_start(Bits{ data: [u8(0x7f), 0x80] }, 1)!
	assert bypass.bypass()! == 1
	assert bypass.range == 510
	assert bypass.offset == 0
	assert bypass.bits.pos == 10
}

fn test_cabac_refill_matches_bit_reader_at_every_phase() ! {
	data := [u8(0xb2), 0x6d, 0x00, 0xff]
	for pos in 0 .. data.len * 8 + 1 {
		for count in 1 .. 8 {
			mut oracle := Bits{data, pos}
			mut refill := oracle
			if expected := oracle.read(count) {
				assert avc_cabac_refill(mut refill, count)! == expected
				assert refill.pos == oracle.pos
			} else {
				if _ := avc_cabac_refill(mut refill, count) {
					assert false, 'accepted a truncated refill at ${pos} of length ${count}'
				} else {
					assert err.msg() == 'truncated or invalid codec bit field'
				}
				assert refill.pos == pos
			}
		}
	}
	mut empty := Bits{}
	if _ := avc_cabac_refill(mut empty, 1) {
		assert false, 'accepted a refill from an empty buffer'
	}
	assert empty.pos == 0
}

fn test_cabac_renormalization_boundary_and_truncation() ! {
	mut bits := Bits{
		data: [u8(0xfe)]
	}
	width, offset := avc_cabac_renorm(mut bits, 2, 1)!
	assert width == 256
	assert offset == 255
	assert bits.pos == 7
	bits.pos = 2
	if _, _ := avc_cabac_renorm(mut bits, 2, 1) {
		assert false, 'accepted a six-bit refill that needs seven'
	}
	assert bits.pos == 2
	if _, _ := avc_cabac_renorm(mut bits, 0, 0) {
		assert false, 'accepted an arithmetic interval that cannot normalize'
	}

	// The five-bit LPS refill only has four bits left; no state is committed.
	mut a := avc_cabac_start(Bits{ data: [u8(0xfe), 0x80] }, 6)!
	a.bits.pos = 12
	mut context := AvcCabacContext{
		state_idx: 62
	}
	if _ := a.regular(mut context) {
		assert false, 'accepted a truncated CABAC decision'
	}
	assert a.bits.pos == 12
	assert a.range == 510
	assert a.offset == 509
	assert a.bins_left == 6
	assert context == AvcCabacContext{
		state_idx: 62
	}
	a.bits.pos = 16
	if _ := a.bypass() {
		assert false, 'accepted a truncated CABAC bypass'
	}
	assert a.offset == 509
	assert a.bins_left == 6
}

fn test_cabac_termination_checks_the_consumed_stop_bit_and_zero_words() ! {
	// Bypass subtracts the odd width 305 from 2*304+1. The new offset
	// is even, but the last inserted input bit (the stop bit) is still one.
	mut input_bit := avc_cabac_start(Bits{ data: [u8(0x98), 0x40] }, 3)!
	mut context := AvcCabacContext{
		state_idx: 3
		mps:       1
	}
	assert input_bit.regular(mut context)! == 1
	assert input_bit.bypass()! == 1
	assert input_bit.offset == 304
	assert input_bit.terminate()! == 1
	assert input_bit.bits.pos == 10
	input_bit.finish_slice()!

	for data in [[u8(0xfe), 0x80], [u8(0xfe), 0x80, 0, 0, 0, 0]] {
		mut a := avc_cabac_start(Bits{ data: data }, 3)!
		assert a.terminate()! == 1
		assert a.range == 508
		assert a.bits.pos == 9
		a.finish_slice()!
		if _ := a.bypass() {
			assert false, 'accepted a bin after termination'
		} else {
			assert err.msg() == 'AVC CABAC engine is terminated'
		}
	}
	mut bad_stop := avc_cabac_start(Bits{ data: [u8(0xfe), 0] }, 1)!
	if _ := bad_stop.terminate() {
		assert false, 'accepted a zero stop bit'
	} else {
		assert err.msg() == 'invalid AVC CABAC terminating bit'
	}
	assert bad_stop.range == 510
	assert bad_stop.bins_left == 1
	for data in [[u8(0xfe), 0x81], [u8(0xfe), 0x80, 0], [u8(0xfe), 0x80, 0, 1]] {
		mut a := avc_cabac_start(Bits{ data: data }, 1)!
		assert a.terminate()! == 1
		if _ := a.finish_slice() {
			assert false, 'accepted invalid slice padding'
		}
	}
}

fn test_cabac_final_alignment_policy_has_exactly_one_exception_per_nonzero_width() ! {
	options := [AvcDecoderOptions{}, AvcDecoderOptions{
		allow_x264_cabac_padding_bit: true
	}, AvcDecoderOptions{
		allow_x264_cabac_final_alignment_bit: true
	}]
	for is_b in [false, true] {
		for option_idx, option in options {
			for padding in 0 .. 8 {
				for value in 0 .. (1 << padding) {
					mut a := AvcCabac{
						bits:           Bits{
							pos:  16 - padding
							data: [u8(0xfe), u8((1 << padding) | value)]
						}
						range:          510
						offset:         509
						bins_left:      1
						padding_policy: option.cabac_padding_policy(is_b)
					}
					want := value == 0 || (value == 1 && (option_idx == 2
						|| (option_idx == 1 && (!is_b || padding == 6))))
					if _ := a.end_macroblock(true) {
						assert want
					} else {
						assert !want && err.msg() == 'nonzero codec alignment padding'
					}
				}
			}
		}
	}
}

fn test_cabac_final_alignment_option_keeps_arithmetic_stop_geometry_and_words_checks() ! {
	inputs := [[u8(0xfe), 0x01], [u8(0xfe), 0x81, 0, 0], [u8(0xfe), 0x80, 0],
		[u8(0xfe), 0x80, 0, 1]]
	messages := ['invalid AVC CABAC terminating bit', 'nonzero codec alignment padding',
		'invalid AVC CABAC trailing zero words', 'invalid AVC CABAC trailing zero words']
	for index, data in inputs {
		mut a := avc_cabac_start(Bits{ data: data }, 1)!
		a.padding_policy = .x264_final_byte
		if _ := a.end_macroblock(true) {
			assert false, 'accepted invalid CABAC end under the final alignment policy'
		} else {
			assert err.msg() == messages[index]
		}
	}

	mut conforming := avc_cabac_start(Bits{ data: [u8(0xfe), 0x80, 0, 0] }, 1)!
	conforming.padding_policy = .x264_final_byte
	conforming.end_macroblock(true)!

	mut early := avc_cabac_start(Bits{ data: [u8(0xfe), 0x81] }, 1)!
	early.padding_policy = .x264_final_byte
	if _ := early.end_macroblock(false) {
		assert false, 'accepted an early stop with an otherwise permitted alignment bit'
	} else {
		assert err.msg() == 'High AVC CABAC slice end does not match picture geometry'
	}
}

fn test_cabac_terminate_zero_refills_exactly_one_bit() ! {
	mut a := avc_cabac_start(Bits{ data: [u8(0x7e), 0xc0] }, 2)!
	a.range = 256
	assert a.offset == 253
	assert a.terminate()! == 0
	assert a.range == 508
	assert a.offset == 507
	assert a.bits.pos == 10

	a.range = 256
	a.offset = 253
	a.bits.pos = 16
	if _ := a.terminate() {
		assert false, 'accepted a terminating decision with a missing refill bit'
	}
	assert a.range == 256
	assert a.offset == 253
	assert a.bins_left == 1
}

fn test_cabac_bin_budget_and_probability_bounds() ! {
	mut a := avc_cabac_start(Bits{ data: [u8(0), 0] }, 1)!
	mut invalid := AvcCabacContext{
		state_idx: 63
	}
	if _ := a.regular(mut invalid) {
		assert false, 'accepted reserved regular context state'
	}
	mut context := AvcCabacContext{
		state_idx: 62
	}
	assert a.regular(mut context)! == 0
	assert context.state_idx == 62
	assert a.bits.pos == 9
	if _ := a.terminate() {
		assert false, 'accepted a bin beyond the budget without reading any more bits'
	} else {
		assert err.msg() == 'AVC CABAC bin budget exhausted'
	}
	if _ := a.finish_slice() {
		assert false, 'accepted a slice with no terminating bin'
	}
}

fn test_cabac_extra_work_is_charged_to_successful_bypass_bits_only() ! {
	mut a := avc_cabac_start(Bits{ data: [u8(0), 0] }, 2)!
	a.bypass_credit = 1
	assert a.bypass()! == 0
	assert a.bits.pos == 10 && a.bypass_credit == 0 && a.bins_left == 2
	assert a.bypass()! == 0
	assert a.bits.pos == 11 && a.bypass_credit == 0 && a.bins_left == 1

	mut limited := avc_cabac_start(Bits{ data: [u8(0), 0] }, 1)!
	limited.bypass_credit = 5
	mut context := AvcCabacContext{
		state_idx: 62
	}
	assert limited.regular(mut context)! == 0
	if _ := limited.regular(mut context) {
		assert false, 'regular decision spent bypass credit'
	} else {
		assert err.msg() == 'AVC CABAC bin budget exhausted'
	}
	if _ := limited.terminate() {
		assert false, 'termination spent bypass credit'
	} else {
		assert err.msg() == 'AVC CABAC bin budget exhausted'
	}
	assert limited.bypass_credit == 5 && limited.bits.pos == 9

	a.bits.pos = 16
	a.bypass_credit = 1
	if _ := a.bypass() {
		assert false, 'bypass credit was available beyond the physical input'
	} else {
		assert err.msg() == 'truncated or invalid codec bit field'
	}
	assert a.bypass_credit == 1 && a.bins_left == 1 && a.bits.pos == 16
}

fn test_cabac_vcl_reader_keeps_baseline_limits_and_unescapes_padding() ! {
	// A non-reference VCL NAL ends in one zero word and an emulation byte.
	nal := [u8(0x01), 0xfe, 0x80, 0, 0, 3]
	header := avc_cabac_vcl_reader(nal)!
	assert header.data == [u8(0xfe), 0x80, 0, 0]
	mut a := avc_cabac_start(header, 1)!
	assert a.terminate()! == 1
	a.finish_slice()!
	for bad_nal in [
		[u8(0x65), 0, 0, 3, 4],
		[u8(0x01), 0xfe, 0x80, 0],
		[u8(0x05), 0xfe, 0x80],
		[u8(0x81), 0xfe, 0x80],
	] {
		if _ := avc_cabac_vcl_reader(bad_nal) {
			assert false, 'accepted an invalid CABAC NAL'
		}
	}
	if _ := nal_rbsp([u8(0x41), 0xfe, 0x80, 0, 0, 3], 1) {
		assert false, 'Baseline reader accepted CABAC trailing padding'
	}
}

fn test_cabac_reads_real_libx264_p_and_b_skip_and_termination() ! {
	override := os.getenv('NICO_AVC_CABAC_TESTDATA')
	dir := if override == '' {
		os.join_path(os.dir(@FILE), 'testdata', 'avc_cabac')
	} else {
		override
	}
	data := os.read_bytes(os.join_path(dir, 'cabac.mp4'))!
	moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
	assert moofs.len == 4
	init := parse_init(data[..moofs[0].start])!
	track := init.tracks[0]
	assert track.config[1] == 100 // High.
	assert track.config[4] & 3 == 3
	samples := demux_fragment(init, data[moofs[0].start..])!
	assert samples.len == 4
	assert samples[1].pts > samples[2].pts
	mut decoder := new_avc_decoder(track)!
	assert decoder.sps.max_refs == 2
	if _ := decoder.decode(samples[0]) {
		assert false, 'accepted nonzero CABAC padding on the fixture IDR'
	} else {
		assert err.msg() == 'nonzero codec alignment padding'
	}
	for i, sample in samples[1..] {
		b_picture := i > 0
		nal := avc_sample_nal(sample, 4)!
		assert (nal[0] & 0x60 == 0) == b_picture
		if b_picture {
			assert nal[nal.len - 2..] == [u8(0xe0), if i == 1 {
				u8(0x81)
			} else {
				u8(0x80)
			}]
		}
		mut header := avc_cabac_vcl_reader(nal)!
		// Header extent and QPY from FFmpeg trace_headers, checked when regenerated.
		header.pos = if b_picture { 25 } else { 24 }
		mut a := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, 1)!)!
		mut skip := avc_cabac_skip_contexts(if b_picture { .b } else { .p }, 0, 24)!
		stop := if b_picture { 41 } else { 33 }
		assert a.bits.pos == stop
		assert a.offset == if b_picture {
			449
		} else {
			303
		}
		assert skip.models[0].state_idx == if b_picture {
			27
		} else {
			3
		}
		assert skip.read(mut a, false, false)!
		assert a.range == if b_picture {
			451
		} else {
			305
		}
		assert a.terminate()! == 1
		assert a.bits.pos == stop
		if i == 1 {
			// This native B NAL has a one in the alignment bits after the stop.
			if _ := a.finish_slice() {
				assert false, 'accepted a nonzero post-termination alignment bit'
			} else {
				assert err.msg() == 'nonzero codec alignment padding'
			}
			a.padding_policy = .x264_final_byte
			a.finish_slice()!
		} else {
			a.finish_slice()!
		}
	}
}

fn test_cabac_benchmark() ! {
	$if cabac_bench ? {
		bins := 1_000_000
		header := Bits{
			data: []u8{len: bins / 8 + 2}
		}
		mut decision := avc_cabac_start(header, bins)!
		mut bypass := avc_cabac_start(header, bins)!
		mut context := AvcCabacContext{
			state_idx: 62
		}
		mut bins_sum := 0
		mut watch := time.new_stopwatch()
		for _ in 0 .. bins {
			bins_sum += decision.regular(mut context)!
		}
		regular_time := watch.elapsed().nanoseconds()
		watch.restart()
		for _ in 0 .. bins {
			bins_sum += bypass.bypass()!
		}
		bypass_time := watch.elapsed().nanoseconds()
		println('CABAC ${bins} bins: regular ${regular_time} ns; bypass ${bypass_time} ns')
		assert bins_sum == 0
		assert decision.bins_left == 0
		assert bypass.bins_left == 0
	}
}
