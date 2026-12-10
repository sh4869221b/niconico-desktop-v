module media

import encoding.binary
import os

fn test_avc_multiref_reference_context_and_second_entry_defaults() ! {
	mut models := avc_cabac_p_models(40)
	// Offset 509 at QP 40 follows the upper sub-interval for both bins,
	// giving unary 11. Slot 2 would require more than the supported two entries.
	mut a := avc_cabac_start(Bits{ data: [u8(0xfe), 0xff, 0xff] }, 8)!
	if _ := models.ref_index(mut a, 0, 0, 2) {
		assert false, 'accepted an out-of-range CABAC reference index'
	} else {
		assert err.msg() == 'High AVC CABAC reference index exceeds the active reference list'
	}
	// Luma denominator 1, chroma denominator 0, defaults for slot 0,
	// explicit luma weight 3 / offset -7 only for slot 1.
	mut r := Bits{
		data: [u8(0x52), 0x61, 0xe0]
	}
	table := avc_pred_weight_table(mut r, 2)!
	assert table.entries[0].y == AvcPredWeight{1, 2, 0}
	assert table.entries[1].y == AvcPredWeight{1, 3, -7}
	assert table.entries[0].cb == table.entries[1].cr
	assert r.pos == 20
}

fn test_avc_b_three_refs_rejects_unterminated_index_at_the_third_bin() ! {
	mut models := avc_cabac_b_models(40)
	mut a := avc_cabac_start(Bits{ data: [u8(0xfe), 0xff, 0xff] }, 8)!
	if _ := models.ref_index(mut a, 0, 0, 3) {
		assert false, 'accepted a fourth B reference index'
	} else {
		assert err.msg() == 'High AVC CABAC reference index exceeds the active reference list'
	}
	assert a.bins_left == 5
}

fn test_avc_fourref_rejects_unterminated_index_at_the_fourth_bin() ! {
	mut models := avc_cabac_p_models(40)
	mut a := avc_cabac_start(Bits{ data: [u8(0xfe), 0xff, 0xff] }, 8)!
	if _ := models.ref_index(mut a, 0, 0, 4) {
		assert false, 'accepted a fifth CABAC reference index'
	} else {
		assert err.msg() == 'High AVC CABAC reference index exceeds the active reference list'
	}
	assert a.bins_left == 4
}

fn test_avc_fourref_reads_four_weight_entries_and_checks_vui_budget() ! {
	// Shared denominators 1/0, identity for slots 0–2, luma weight 3/offset -7 for slot 3.
	mut weight_bits := Bits{
		data: [u8(0x50), 0x26, 0x1e]
	}
	weights := avc_pred_weight_table(mut weight_bits, 4)!
	for slot in 0 .. 3 {
		assert weights.entries[slot].y == AvcPredWeight{1, 2, 0}
	}
	assert weights.entries[3].y == AvcPredWeight{1, 3, -7}
	assert weight_bits.pos == 24

	// VUI with bitstream restriction and max_dec_frame_buffering equal to 3 or 4.
	mut undersized := Bits{
		data: [u8(0x00), 0xfe, 0x40]
	}
	if _ := avc_vui(mut undersized, 4) {
		assert false, 'accepted VUI buffering smaller than the SPS reference count'
	} else {
		assert err.msg() == 'invalid AVC VUI buffering restriction'
	}
	mut sufficient := Bits{
		data: [u8(0x00), 0xfe, 0x50]
	}
	avc_vui(mut sufficient, 4)!
	assert sufficient.pos == 20
}

fn test_avc_multiref_predicts_matching_partition_and_skip() {
	mut grid := avc_motion_grid(3, 2)
	left := AvcPartition{12, 16, 4, 4}
	above := AvcPartition{16, 12, 4, 4}
	right_above := AvcPartition{32, 12, 4, 4}
	part := AvcPartition{16, 16, 16, 8}
	grid.store(left, AvcMotion{8, 0})
	grid.store_cell(above, AvcMotionCell{ vector: AvcMotion{20, 0}, ready: true, ref_idx: 1 })
	grid.store(right_above, AvcMotion{12, 0})
	assert grid.predict(part, false, 1) == AvcMotion{20, 0}
	assert grid.predict(part, false, 0) == AvcMotion{12, 0}
	// A zero MV on ref 1 cannot trigger the P_Skip ref-0 shortcut.
	grid.store_cell(above, AvcMotionCell{ ready: true, ref_idx: 1 })
	assert grid.predict(AvcPartition{16, 16, 16, 16}, true, 0) == AvcMotion{8, 0}
	grid.store(above, AvcMotion{})
	assert grid.predict(AvcPartition{16, 16, 16, 16}, true, 0) == AvcMotion{}

	mut top := avc_motion_grid(2, 1)
	top.store_cell(AvcPartition{0, 0, 16, 16}, AvcMotionCell{
		vector:  AvcMotion{12, 0}
		ready:   true
		ref_idx: 1
	})
	// At the top edge, A supplies the predictor even if its ref differs.
	assert top.predict(AvcPartition{16, 0, 16, 16}, false, 0) == AvcMotion{12, 0}
}

fn test_avc_multiref_filter_with_equal_vectors_uses_picture_identity() {
	mut plane := avc_plane(2, 1, 16)
	for i in 0 .. plane.pixels.len {
		plane.pixels[i] = if i % 32 < 16 { u8(100) } else { u8(104) }
	}
	mut grid := avc_motion_grid(2, 1)
	grid.store(AvcPartition{0, 0, 16, 16}, AvcMotion{})
	grid.store_cell(AvcPartition{16, 0, 16, 16}, AvcMotionCell{ ready: true, ref_idx: 1 })
	picture := AvcDeblockPicture{
		width:        2
		height:       1
		qps:          [u8(36), 36]
		luma_counts:  []u8{len: 32}
		motion_cells: grid.cells
	}
	assert picture.strength(0, 1, 3, 4) == 1
	aliased := AvcDeblockPicture{
		...picture
		p_ref_slots: [u8(0), 0]
	}
	assert aliased.strength(0, 1, 3, 4) == 0
	// Spatial direct still sees the logical index of each co-located block.
	assert avc_colocated_zero_masks(grid, AvcMotionGrid{}, 2, 1) == [u8(15), 0]

	AvcDeblock{
		enabled: true
	}.plane(mut plane, picture, 0)
	assert plane.pixels[14..18] == [u8(101), 102, 102, 103]
	grid.store(AvcPartition{16, 0, 16, 16}, AvcMotion{})
	assert picture.strength(0, 1, 3, 4) == 0
}

fn avc_multiref_test_window(curr u32, numbers []u32) AvcReference {
	mut reference := AvcReference{
		next_frame: curr
		count:      numbers.len
	}
	for slot, number in numbers {
		reference.frame_nums[slot] = number
	}
	return reference
}

fn test_avc_b_mmco1_resolves_signed_picnum_across_wrap() ! {
	reference := avc_multiref_test_window(1, [u32(0), 15, 13])
	mut bits := Bits{
		data: [u8(0xa5)]
	} // flag 1, MMCO 1, difference_minus1=1, end.
	plan := avc_reference_b_marking(mut bits, reference, 16, 4)!
	assert plan.adaptive && plan.remove_slots[0] == 1 && bits.pos == 8
	// The target for a distance of three would be signed PicNum -2 (frame 14).
	bits = Bits{
		data: [u8(0xa7)]
	}
	if _ := avc_reference_b_marking(mut bits, reference, 16, 4) {
		assert false, 'resolved an absent signed PicNum'
	} else {
		assert err.msg() == 'AVC reference B MMCO 1 targets an unavailable short-term picture'
	}
	// An adaptive no-op can use spare capacity, but must not evict on its own.
	bits = Bits{
		data: [u8(0xc0)]
	}
	empty := avc_reference_b_marking(mut bits, reference, 16, 4)!
	assert empty.adaptive && empty.remove_slots[0] == -1
	bits = Bits{
		data: [u8(0xc0)]
	}
	if _ := avc_reference_b_marking(mut bits, reference, 16, 3) {
		assert false, 'accepted adaptive marking without room for the current reference'
	} else {
		assert err.msg() == 'AVC reference B adaptive marking exceeds the reference budget'
	}
}

fn test_avc_b_mmco1_pair_uses_the_same_current_pic_num_across_wrap() ! {
	reference := avc_multiref_test_window(1, [u32(0), 15, 13])
	// Flag 1, op 1 and diff_minus1 1, op 1 and diff_minus1 3, then 0.
	// The two signed targets are -1 and -3 relative to the same CurrPicNum.
	mut bits := Bits{
		data: [u8(0xa4), 0x89]
	}
	plan := avc_reference_b_marking(mut bits, reference, 16, 4)!
	assert plan.adaptive && plan.remove_slots == [1, 2]! && bits.pos == 16
}

fn test_avc_p_mmco1_pair_preserves_picnum_and_poc_wrap() ! {
	mut previous := avc_multiref_test_window(1, [u32(0), 15, 13])
	previous.pocs[0] = AvcPoc0{15, 0, 15, 15}
	// Both differences are relative to current frame_num 1, targeting
	// signed PicNums -1 and -3 in the old DPB.
	mut bits := Bits{
		data: [u8(0xa4), 0x89]
	}
	assert bits.read(1)! == 1
	diffs := avc_mmco1_differences(mut bits, bits.ue()!, 'P')!
	assert bits.pos == 16 && diffs == [i64(2), 4]!
	marking := previous.mmco1_removals(diffs, 16, 'P')!
	assert marking.adaptive && marking.remove_slots == [1, 2]!
	assert previous.short_term_slots(16)[..3] == [u8(0), 1, 2]

	poc := AvcPoc0Syntax{1, 0}.derive(4, previous.pocs[0], false)!
	mut decoder := AvcDecoder{
		sps:       Sps{
			max_refs:   3
			frame_bits: 4
		}
		reference: previous
	}
	decoder.store_avc_reference(AvcDecodedPicture{ poc: poc, marking: marking }, previous,
		false)!
	stored := decoder.reference or { return error('missing P window after wrap') }
	assert stored.count == 2 && stored.next_frame == 2
	assert stored.frame_nums[..2] == [u32(1), 0]
	assert stored.short_term_slots(16)[..2] == [u8(0), 1]
	assert stored.pocs[0] == AvcPoc0{1, 16, 17, 17}
}

fn test_avc_adaptive_marking_rejects_a_duplicate_after_frame_num_wrap() ! {
	previous := avc_multiref_test_window(0, [u32(15), 0])
	mut decoder := AvcDecoder{
		sps:                  Sps{
			max_refs:   2
			frame_bits: 4
		}
		reference:            previous
		b_between_references: true
	}
	marking := previous.mmco1_removals([i64(1), 0]!, 16, 'P')!
	assert marking.remove_slots[0] == 0
	if _ := decoder.store_avc_reference(AvcDecodedPicture{ marking: marking }, previous,
		false)
	{
		assert false, 'accepted a wrapped reference collision'
	} else {
		assert err.msg() == 'AVC short-term reference frame_num is still live at wrap'
	}
	after := decoder.reference or { return error('lost references after duplicate rejection') }
	assert after == previous && decoder.b_between_references
}

fn test_avc_p_reference_modifications_wrap_and_fill_slots() ! {
	// CurrPicNum 1, DPB frame_num [0,15,14,13]. (0,3),(1,2),(1,15), then 3,
	// selects [13,0,0] via both wrap directions and a repeat across a full cycle.
	mut bits := Bits{
		data: [u8(0x91), 0x34, 0x10, 0x20]
	}
	wrapped := avc_p_reference_modifications(mut bits, 3, 16)!
	slots := wrapped.slots(3, avc_multiref_test_window(1, [u32(0), 15, 14, 13]), 16)!
	assert bits.pos == 29 && slots == [u8(3), 0, 0, avc_missing_reference, avc_missing_reference]!

	// One stored picture and two active entries. Both index slots name PicNum 1.
	bits = Bits{
		data: [u8(0xe1), 0x02, 0x00]
	}
	duplicate := avc_p_reference_modifications(mut bits, 2, 16)!
	repeated := duplicate.slots(2, avc_multiref_test_window(2, [u32(1)]), 16)!
	assert bits.pos == 17 && repeated == [u8(0), 0, avc_missing_reference, avc_missing_reference, avc_missing_reference]!

	// Inserting from outside the active prefix preserves the remaining first entry.
	bits = Bits{
		data: [u8(0x90), 0x80]
	}
	outside := avc_p_reference_modifications(mut bits, 2, 16)!
	reordered := outside.slots(2, avc_multiref_test_window(1, [u32(0), 15, 14, 13]), 16)!
	assert bits.pos == 11 && reordered == [u8(3), 0, avc_missing_reference, avc_missing_reference, avc_missing_reference]!
}

fn test_avc_p_reference_modification_rejects_bad_commands_and_slots() ! {
	for expected, data in {
		'AVC P reference list modification is empty':                           [
			u8(0x20),
		]
		'AVC P reference list modification exceeds the active reference count': [
			u8(0xf2),
			0x00,
		]
		'AVC P long-term reference list modification is unsupported':           [
			u8(0x72),
			0x00,
		]
		'invalid AVC P reference list modification idc':                        [
			u8(0x28),
		]
		'AVC P reference list modification difference exceeds MaxPicNum':       [
			u8(0x84),
			0x48,
		]
		'truncated or invalid codec bit field':                                 [
			u8(0xc0),
		]
	} {
		mut bits := Bits{
			data: data
		}
		if _ := avc_p_reference_modifications(mut bits, 1, 16) {
			assert false, 'accepted an invalid P list modification'
		} else {
			assert err.msg() == expected
		}
	}

	for expected, data in {
		'AVC P reference list modification selects a missing short-term picture': [
			u8(0x98),
			0x80,
		]
		'AVC P active reference list is incomplete':                              [
			u8(0xc8),
		]
	} {
		mut bits := Bits{
			data: data
		}
		modifications := avc_p_reference_modifications(mut bits, 2, 16)!
		if _ := modifications.slots(2, avc_multiref_test_window(2, [u32(1)]), 16) {
			assert false, 'accepted a list with an unavailable reference'
		} else {
			assert err.msg() == expected
		}
	}
}

struct AvcMultirefSyntax {
	skips   int
	parents [max_avc_cabac_references]int
	shapes  [4]int
	mixed   int
}

fn avc_multiref_syntax(decoder AvcDecoder, sample Sample, frame_num u32) !AvcMultirefSyntax {
	nal := avc_sample_nal(sample, decoder.length_size)!
	mut header := avc_cabac_vcl_reader(nal)!
	slice := avc_p_header(mut header, decoder.sps, decoder.pps, frame_num)!
	mut a := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, 920)!)!
	mut models := avc_cabac_p_models(slice.qp)
	mut deltas := avc_motion_grid(40, 23)
	mut states := []AvcCabacPState{len: 920}
	mut previous_delta := 0
	mut skips := 0
	mut parents := [max_avc_cabac_references]int{}
	mut shapes := [4]int{}
	mut mixed := 0
	for pos in 0 .. 920 {
		left := if pos % 40 > 0 { states[pos - 1] } else { AvcCabacPState{} }
		above := if pos >= 40 { states[pos - 40] } else { AvcCabacPState{} }
		mb := avc_cabac_p_macroblock(mut a, mut models, decoder.pps.transform8x8, AvcCabacPNeighbors{left, above},
			previous_delta, pos, mut deltas, slice.active_refs)!
		assert mb.intra_kind == .none
		if mb.skipped {
			assert mb.parts[0].ref_idx == 0
			skips++
		} else {
			shapes[mb.mb_type]++
			mut selected := u32(0)
			mut region_refs := [4]u8{}
			for part in mb.parts[..mb.part_count] {
				geometry := part.geometry
				selected |= u32(1) << part.ref_idx
				if mb.mb_type != 3 {
					parents[part.ref_idx]++
				} else {
					region := 2 * (geometry.y % 16 / 8) + geometry.x % 16 / 8
					if geometry.x % 8 == 0 && geometry.y % 8 == 0 {
						parents[part.ref_idx]++
						region_refs[region] = part.ref_idx
					}
					assert region_refs[region] == part.ref_idx
				}
			}
			mixed += int(selected & (selected - 1) != 0)
		}
		states[pos] = mb.state()
		previous_delta = mb.qp_delta
		a.end_macroblock(pos + 1 == 920)!
	}
	return AvcMultirefSyntax{skips, parents, shapes, mixed}
}

fn avc_multiref_load(dir string, name string, count int) !(Track, []Sample) {
	data := os.read_bytes(os.join_path(dir, name + '.mp4'))!
	moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
	assert moofs.len == count
	init := parse_init(data[..moofs[0].start])!
	samples := demux_fragment(init, data[moofs[0].start..])!
	assert samples.len == count
	return init.tracks[0], samples.map(Sample{ ...it, data: it.data.clone() })
}

fn avc_multiref_compare(frame VideoFrame, ref []u8, height int) {
	assert frame.width == 640 && frame.height == height
	luma := 640 * height
	cb_end := luma + luma / 4
	assert frame.y == ref[..luma]
	assert frame.cb == ref[luma..cb_end]
	assert frame.cr == ref[cb_end..]
}

fn avc_multiref_reject(mut decoder AvcDecoder, sample Sample, reason string) ! {
	before := decoder.reference or { return error('missing references before test failure') }
	if _ := decoder.decode(sample) {
		assert false, 'accepted a two-reference negative test'
	} else {
		assert err.msg() == reason
	}
	after := decoder.reference or { return error('lost references on test failure') }
	assert before == after
}

fn avc_multiref_header_negatives(mut decoder AvcDecoder, sample Sample) ! {
	// P frame_num=1, then either defaults with no second available frame,
	// override to three, one with a list modification, or one with adaptive marking.
	for tail, reason in {
		u8(0x3e): 'AVC P active reference list is incomplete'
		u8(0x60): 'AVC P active reference count exceeds the sequence budget'
		u8(0xc0): 'truncated or invalid codec bit field'
		u8(0xa0): 'truncated or invalid codec bit field'
	} {
		first := if tail == 0x3e { u8(0xe2) } else { u8(0xe3) }
		data := [u8(0), 0, 0, 3, 0x41, first, tail]
		avc_multiref_reject(mut decoder, Sample{ ...sample, data: data }, reason)!
	}
}

fn test_avc_cabac_multiref_native_360p() ! {
	dir := os.getenv('NICO_AVC_CABAC_MULTIREF_TESTDATA')
	if dir == '' {
		return
	}
	for name in ['wrap', 'weighted', 'checker'] {
		weighted := name == 'weighted'
		count := match name {
			'wrap' { 18 }
			'weighted' { 4 }
			else { 3 }
		}
		track, samples := avc_multiref_load(dir, name, count)!
		mut decoder := new_avc_decoder(track)!
		assert decoder.sps.max_refs == 2 && decoder.sps.frame_bits == 4
		assert decoder.pps.l0_default == 1 && decoder.pps.weighted_pred == weighted
		visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
		coded := os.read_bytes(os.join_path(dir, name + '_coded.yuv'))!
		size, full_size := 345600, 353280
		assert visible.len == count * size && coded.len == count * full_size
		for i, sample in samples {
			if i == 1 && !weighted {
				avc_multiref_header_negatives(mut decoder, sample)!
			}
			if i == 2 {
				mut malformed := sample.data.clone()
				malformed << u8(0x80)
				binary.big_endian_put_u32(mut malformed, u32(malformed.len - 4))
				avc_multiref_reject(mut decoder, Sample{ ...sample, data: malformed },
					'invalid AVC CABAC trailing zero words')!
				// A non-reference slice must never enter the reference window.
				mut nonref := sample.data.clone()
				nonref[4] &= 0x1f
				avc_multiref_reject(mut decoder, Sample{ ...sample, data: nonref }, 'unsupported AVC non-reference slice header')!
				// A truncated reference B header must fail before any DPB update.
				b_slice := [u8(0), 0, 0, 2, 0x41, 0xa0]
				avc_multiref_reject(mut decoder, Sample{ ...sample, data: b_slice }, 'truncated or invalid codec bit field')!
			}
			if i > 0 {
				nal := avc_sample_nal(sample, decoder.length_size)!
				mut header := avc_cabac_vcl_reader(nal)!
				slice := avc_p_header(mut header, decoder.sps, decoder.pps, u32(i % 16))!
				assert slice.deblock.enabled && slice.active_refs == if i == 1 {
					1
				} else {
					2
				}
				if weighted && i == 2 {
					assert slice.weights.entries[0] == AvcPredWeights{AvcPredWeight{7, 127, 13}, AvcPredWeight{6, 63, 7}, AvcPredWeight{6, 65, 2}}
					assert slice.weights.entries[1] == AvcPredWeights{AvcPredWeight{7, 128, 0}, AvcPredWeight{6, 64, 0}, AvcPredWeight{6, 64, 0}}
				}
			}
			if i == 2 && !weighted {
				syntax := avc_multiref_syntax(decoder, sample, 2)!
				if name == 'wrap' {
					assert syntax.skips == 786 && syntax.parents == [0, 134, 0, 0, 0]!
				} else {
					assert syntax.skips == 642 && syntax.parents == [433, 433, 0, 0, 0]!
					assert syntax.shapes == [6, 85, 29, 158]! && syntax.mixed == 271
				}
			}
			if (name == 'wrap' && i >= 4) || (weighted && i == 3) {
				syntax := avc_multiref_syntax(decoder, sample, u32(i % 16))!
				assert syntax.skips == 920
			}
			if (name == 'wrap' && i == 3) || (weighted && i == 2) {
				// Prove slot 1 supplies pixels, including after the IDR was evicted.
				prior := decoder.reference or { return error('missing test reference') }
				mut control := decoder
				mut altered := prior.frames
				altered[1] = prior.frames[0]
				control.reference = AvcReference{
					...prior
					frames: altered
				}
				wrong := control.decode(sample)!
				assert wrong.y != visible[i * size..i * size + 230400]
			}
			out := decoder.decode(sample)!
			assert out.pts == sample.pts && out.timescale == sample.timescale
			avc_multiref_compare(out, visible[i * size..(i + 1) * size], 360)
			ref := decoder.reference or { return error('missing reconstructed reference') }
			avc_multiref_compare(ref.frames[0], coded[i * full_size..(i + 1) * full_size],
				368)
			assert ref.next_frame == u32((i + 1) % 16)
			if i == 0 {
				assert ref.count == 1
			} else {
				assert ref.count == 2
				older := ref.frames[1]
				assert older.pts == samples[i - 1].pts
				avc_multiref_compare(older, coded[(i - 1) * full_size..i * full_size],
					368)
			}
		}
		mut bad_idr := samples[0].data.clone()
		bad_idr << u8(0x80)
		binary.big_endian_put_u32(mut bad_idr, u32(bad_idr.len - 4))
		avc_multiref_reject(mut decoder, Sample{ ...samples[0], data: bad_idr }, 'invalid AVC CABAC trailing zero words')!
		decoder.decode(samples[0])!
		ref := decoder.reference or { return error('missing reference after IDR seek') }
		assert ref.count == 1 && ref.next_frame == 1
		avc_multiref_compare(decoder.decode(samples[1])!, visible[size..2 * size], 360)
	}
}

fn test_avc_cabac_fourref_native_wrap_and_budget() ! {
	dir := os.getenv('NICO_AVC_CABAC_FOURREF_TESTDATA')
	if dir == '' {
		return
	}
	budget_track, _ := avc_multiref_load(dir, 'five_slots', 1)!
	_, sps, _ := avc_config(budget_track.config, true)!
	assert sps.max_refs == 5
	if _ := new_avc_decoder(budget_track) {
		assert false, 'accepted a fifth DPB slot'
	} else {
		assert err.msg() == 'AVC sequence exceeds the supported short-term reference budget'
	}

	track, samples := avc_multiref_load(dir, 'fourref_wrap', 18)!
	mut decoder := new_avc_decoder(track)!
	assert decoder.sps.max_refs == 4 && decoder.sps.frame_bits == 4 && decoder.sps.poc_bits == 0
	assert decoder.pps.l0_default == 3 && !decoder.pps.weighted_pred
	visible := os.read_bytes(os.join_path(dir, 'fourref_wrap.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'fourref_wrap_coded.yuv'))!
	size, full_size := 345600, 353280
	assert visible.len == 18 * size && coded.len == 18 * full_size
	for i, sample in samples {
		expected := visible[i * size..(i + 1) * size]
		if i > 0 {
			nal := avc_sample_nal(sample, decoder.length_size)!
			mut header := avc_cabac_vcl_reader(nal)!
			slice := avc_p_header(mut header, decoder.sps, decoder.pps, u32(i % 16))!
			assert slice.deblock.enabled && slice.active_refs == if i < 4 {
				i
			} else {
				4
			}
		}
		if i == 1 {
			// Correct frame_num and default list syntax, but only the IDR exists.
			missing := [u8(0), 0, 0, 3, 0x41, 0xe2, 0x3e]
			avc_multiref_reject(mut decoder, Sample{ ...sample, data: missing }, 'AVC P active reference list is incomplete')!
		}
		if i == 4 {
			// frame_num=4 and num_ref_idx_l0_active_minus1=4.
			too_many := [u8(0), 0, 0, 3, 0x41, 0xe9, 0x28]
			avc_multiref_reject(mut decoder, Sample{ ...sample, data: too_many }, 'AVC P active reference count exceeds the sequence budget')!
			mut bad := sample.data.clone()
			bad << u8(0x80)
			binary.big_endian_put_u32(mut bad, u32(bad.len - 4))
			avc_multiref_reject(mut decoder, Sample{ ...sample, data: bad }, 'invalid AVC CABAC trailing zero words')!
			prior := decoder.reference or { return error('missing four reference pictures') }
			for slot in [2, 3] {
				mut control := decoder
				mut altered := prior.frames
				altered[slot] = prior.frames[0]
				control.reference = AvcReference{
					...prior
					frames: altered
				}
				wrong := control.decode(sample)!
				assert wrong.y != expected[..230400]
			}
			syntax := avc_multiref_syntax(decoder, sample, 4)!
			assert syntax.skips == 230 && syntax.parents == [0, 230, 230, 230, 0]!
			assert syntax.shapes == [690, 0, 0, 0]!
		}
		if i == 5 {
			prior := decoder.reference or { return error('missing four references after eviction') }
			assert prior.frames[3].pts == samples[1].pts
			syntax := avc_multiref_syntax(decoder, sample, 5)!
			assert syntax.skips == 229 && syntax.parents == [0, 0, 0, 691, 0]!
		}
		if i >= 6 {
			syntax := avc_multiref_syntax(decoder, sample, u32(i % 16))!
			assert syntax.skips == 920
		}
		out := decoder.decode(sample)!
		assert out.pts == sample.pts && out.timescale == sample.timescale
		avc_multiref_compare(out, expected, 360)
		ref := decoder.reference or { return error('missing four-reference DPB after decode') }
		assert ref.count == if i < 3 {
			i + 1
		} else {
			4
		}
		assert ref.next_frame == u32((i + 1) % 16)
		for slot in 0 .. ref.count {
			frame := i - slot
			assert ref.frames[slot].pts == samples[frame].pts
			avc_multiref_compare(ref.frames[slot], coded[frame * full_size..(frame + 1) * full_size],
				368)
		}
	}
	mut bad_idr := samples[0].data.clone()
	bad_idr << u8(0x80)
	binary.big_endian_put_u32(mut bad_idr, u32(bad_idr.len - 4))
	avc_multiref_reject(mut decoder, Sample{ ...samples[0], data: bad_idr }, 'invalid AVC CABAC trailing zero words')!
	decoder.decode(samples[0])!
	ref := decoder.reference or { return error('missing IDR after seek') }
	assert ref.count == 1 && ref.next_frame == 1
	for slot in 1 .. max_avc_cabac_references {
		assert ref.frames[slot].y.len == 0
	}
	avc_multiref_compare(decoder.decode(samples[1])!, visible[size..2 * size], 360)
}
