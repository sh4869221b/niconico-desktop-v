module media

import crypto.sha256
import encoding.binary
import os

fn test_avc_motion_prediction_preserves_available_intra_neighbors() {
	mut grid := avc_motion_grid(3, 2)
	part := AvcPartition{16, 16, 16, 16}
	left := AvcPartition{12, 16, 4, 4}
	top := AvcPartition{16, 12, 4, 4}
	top_right := AvcPartition{32, 12, 4, 4}
	top_left := AvcPartition{12, 12, 4, 4}
	intra := AvcMotionCell{
		ready: true
		intra: true
	}
	grid.store_cell(left, intra)
	grid.store_cell(top_right, intra)
	grid.store(top, AvcMotion{8, 0})
	grid.store(top_left, AvcMotion{20, 0})
	// An available intra A has refIdx=-1, so it does not force a zero skip MV.
	assert grid.predict(part, true, 0) == AvcMotion{8, 0}
	grid.store(left, AvcMotion{4, 0})
	grid.store(top, AvcMotion{12, 0})
	// An available intra C contributes zero without falling back to D.
	assert grid.predict(part, false, 0) == AvcMotion{4, 0}
	grid.store_cell(top_right, AvcMotionCell{})
	assert grid.predict(part, false, 0) == AvcMotion{12, 0}
}

fn test_avc_deblock_intra_strength_inside_mixed_picture() {
	mut coefficients := []u8{len: 32}
	coefficients[4] = 1
	picture := AvcDeblockPicture{
		intra_mbs:    [true, false]
		luma_counts:  coefficients
		motion_cells: []AvcMotionCell{len: 32}
	}
	assert picture.strength(0, 0, 0, 1) == 3
	assert picture.strength(0, 1, 3, 4) == 4
	assert picture.strength(1, 0, 4, 3) == 4
	assert picture.strength(1, 1, 4, 5) == 2
}

fn avc_p_intra_load(dir string, name string, count int) !(Track, []Sample) {
	data := os.read_bytes(os.join_path(dir, name + '.mp4'))!
	moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
	assert moofs.len == count
	init := parse_init(data[..moofs[0].start])!
	views := demux_fragment(init, data[moofs[0].start..])!
	assert views.len == count
	return init.tracks[0], views.map(Sample{ ...it, data: it.data.clone() })
}

fn avc_p_intra_compare(frame VideoFrame, picture []u8, height int) {
	assert frame.width == 640 && frame.height == height
	luma := frame.width * height
	chroma := luma / 4
	assert frame.y == picture[..luma]
	assert frame.cb == picture[luma..luma + chroma]
	assert frame.cr == picture[luma + chroma..]
}

fn avc_p_intra_pixel_changes(first []u8, second []u8) int {
	assert first.len == second.len
	mut count := 0
	for index, value in first {
		count += int(value != second[index])
	}
	return count
}

fn test_cabac_p_intra_ordinary_360p_matches_ffmpeg() ! {
	dir := os.getenv('NICO_AVC_CABAC_P_INTRA_TESTDATA')
	if dir == '' {
		return
	}
	name := 'ordinary_p_intra_360p'
	track, samples := avc_p_intra_load(dir, name, 13)!
	fixed_track, fixed := avc_p_intra_load(dir, 'fixed_qp18', 3)!
	assert track.config == fixed_track.config
	assert samples[0].data == fixed[0].data && samples[1].data == fixed[1].data
	visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
	coded := os.read_bytes(os.join_path(dir, name + '_coded.yuv'))!
	unfiltered := os.read_bytes(os.join_path(dir, name + '_unfiltered_p.yuv'))!
	size, coded_size := 345600, 353280
	assert visible.len == 13 * size && coded.len == 13 * coded_size
	assert sha256.sum(visible).hex() == 'f644762d3913b8e2ed59b40406e0dbb8adecb36293a28eb08aae9a34f6f8bd47'
	assert sha256.sum(coded).hex() == 'dc702a2dfae5ca966c0b6c959d20cd7960d6386830277e34e289bda15b0f1417'
	changes := [35606, 34768, 38027, 33959, 35838, 41531, 33897, 41709, 37376, 37520, 37279, 0]!
	assert visible[..size] == unfiltered[..size]
	assert avc_p_intra_pixel_changes(visible[size..2 * size], unfiltered[size..2 * size]) == 1960
	assert avc_p_intra_pixel_changes(visible[12 * size..], unfiltered[12 * size..]) == 25982
	mut decoder := new_avc_decoder(track)!
	assert !decoder.pps.constrained_intra
	for index, sample in samples {
		if index == 2 {
			// Unchanged fixed-QP x264 bytes fail after CABAC termination.
			// Retrying the supported P uses the same committed P1 reference.
			if _ := decoder.decode(fixed[2]) {
				assert false, 'accepted nonzero CABAC alignment padding'
			} else {
				assert err.msg() == 'nonzero codec alignment padding'
			}
		}
		out := decoder.decode(sample)!
		assert out.pts == sample.pts && out.timescale == sample.timescale
		current := visible[index * size..(index + 1) * size]
		avc_p_intra_compare(out, current, 360)
		reference := decoder.reference or { return error('missing mixed P reference') }
		avc_p_intra_compare(reference.frames[0], coded[index * coded_size..(index + 1) * coded_size],
			368)
		if index != 0 {
			assert avc_p_intra_pixel_changes(current, visible[(index - 1) * size..index * size]) == changes[index - 1]
		}
	}
	// The last P is native all-skip. Context 11 applies since every neighbour is skipped.
	nal := avc_sample_nal(samples.last(), decoder.length_size)!
	mut header := avc_cabac_vcl_reader(nal)!
	p_slice := avc_p_header(mut header, decoder.sps, decoder.pps, 12)!
	qp := p_slice.qp
	filter := p_slice.deblock
	assert qp == 31 && filter.enabled
	mut entropy := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, 920)!)!
	mut models := avc_cabac_p_models(qp)
	for index in 0 .. 920 {
		assert models.bin(mut entropy, 11)! == 1
		entropy.end_macroblock(index + 1 == 920)!
	}
}

fn test_cabac_p_constrained_intra_rejects_without_reference_commit() ! {
	dir := os.getenv('NICO_AVC_CABAC_P_INTRA_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_p_intra_load(dir, 'constrained_p_intra', 2)!
	mut decoder := new_avc_decoder(track)!
	assert decoder.pps.constrained_intra
	decoder.decode(samples[0])!
	before := decoder.reference or { return error('missing IDR reference') }
	if _ := decoder.decode(samples[1]) {
		assert false, 'accepted constrained intra prediction in a mixed P slice'
	} else {
		assert err.msg() == 'High AVC CABAC constrained intra prediction in P is unsupported'
	}
	after := decoder.reference or { return error('lost IDR reference') }
	assert before == after
}

fn avc_expect_tail_rejection(mut decoder AvcDecoder, sample Sample, expected string) ! {
	before := decoder.reference or { return error('missing reference before tail rejection') }
	if _ := decoder.decode(sample) {
		assert false, 'accepted an invalid CABAC tail'
	} else {
		assert err.msg() == expected
	}
	after := decoder.reference or { return error('lost reference after tail rejection') }
	assert before == after
}

fn avc_expect_tail_picture(mut decoder AvcDecoder, sample Sample, visible []u8, coded []u8) ! {
	out := decoder.decode(sample)!
	assert out.pts == sample.pts && out.timescale == sample.timescale
	avc_p_intra_compare(out, visible, 360)
	reference := decoder.reference or { return error('missing CABAC reference') }
	avc_p_intra_compare(reference.frames[0], coded, 368)
}

fn test_cabac_tail_native_frame_index_pair_and_corruption() ! {
	dir := os.getenv('NICO_AVC_CABAC_P_INTRA_TESTDATA')
	if dir == '' {
		return
	}
	fixed_track, fixed := avc_p_intra_load(dir, 'fixed_qp18', 3)!
	shifted_track, shifted := avc_p_intra_load(dir, 'fixed_qp18_shifted', 3)!
	assert fixed_track.config == shifted_track.config
	assert fixed[1].data == shifted[1].data
	mut fixed_decoder := new_avc_decoder(fixed_track)!
	mut shifted_decoder := new_avc_decoder(shifted_track)!

	original := avc_sample_nal(fixed[2], fixed_decoder.length_size)!
	canonical := avc_sample_nal(shifted[2], shifted_decoder.length_size)!
	assert original.len == 7450 && canonical.len == original.len
	assert original[..7449] == canonical[..7449]
	assert original.last() == 0xe1 && canonical.last() == 0xe0

	// FFmpeg trace_headers includes the NAL header in offsets. V's RBSP
	// cursor excludes it, so syntax ends at 19 and the CABAC data starts at 24.
	assert fixed_decoder.sps.frame_bits == 4 && fixed_decoder.sps.poc_bits == 0
	assert fixed_decoder.sps.max_refs == 1 && fixed_decoder.pps.l0_default == 0
	assert fixed_decoder.pps.initial_qp == 18 && fixed_decoder.pps.cabac
	mut header := avc_cabac_vcl_reader(original)!
	assert header.data.len == 7448
	p_slice := avc_p_header(mut header, fixed_decoder.sps, fixed_decoder.pps, 2)!
	qp := p_slice.qp
	filter := p_slice.deblock
	assert header.pos == 19 && qp == 18 && filter == AvcDeblock{true, 0, 0}
	bins := avc_cabac_start(header, avc_cabac_single_slice_budget(original.len, 920)!)!
	assert bins.bits.pos == 33 && bins.range == 510 && bins.offset == 230

	visible := os.read_bytes(os.join_path(dir, 'fixed_qp18.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'fixed_qp18_coded.yuv'))!
	size, coded_size := 345600, 353280
	assert visible.len == 3 * size && coded.len == 3 * coded_size
	assert sha256.sum(visible).hex() == 'd9a20c379cdf9f5e20ca63d41f3de39aa170098aac2cd6bfbf7a31b4cbc5d0aa'
	assert sha256.sum(coded).hex() == 'a1a144e88f29d4edb55bc162c6cbf1cac85579b07200f3fc2aa1167fdb8ac58a'
	for index in 0 .. 2 {
		current_visible := visible[index * size..(index + 1) * size]
		current_coded := coded[index * coded_size..(index + 1) * coded_size]
		avc_expect_tail_picture(mut fixed_decoder, fixed[index], current_visible, current_coded)!
		avc_expect_tail_picture(mut shifted_decoder, shifted[index], current_visible,
			current_coded)!
	}
	avc_expect_tail_rejection(mut fixed_decoder, fixed[2], 'nonzero codec alignment padding')!

	// Separate synthetic corruption cases. These change a padding bit
	// other than x264's low bit, the stop bit, or a trailing zero word.
	for mask, reason in {
		u8(0x04): 'nonzero codec alignment padding'
		u8(0x20): 'High AVC CABAC slice end does not match picture geometry'
	} {
		mut bad := shifted[2].data.clone()
		bad[bad.len - 1] ^= mask
		avc_expect_tail_rejection(mut shifted_decoder, Sample{ ...shifted[2], data: bad },
			reason)!
	}
	mut bad_word := shifted[2].data.clone()
	bad_word << [u8(0x00), 0x01]
	binary.big_endian_put_u32(mut bad_word, u32(bad_word.len - 4))
	avc_expect_tail_rejection(mut shifted_decoder, Sample{ ...shifted[2], data: bad_word },
		'invalid AVC CABAC trailing zero words')!
	avc_expect_tail_picture(mut shifted_decoder, shifted[2], visible[2 * size..], coded[2 * coded_size..])!
	mut compatible := new_avc_decoder_with_options(fixed_track, AvcDecoderOptions{
		allow_x264_cabac_padding_bit: true
	})!
	for index, sample in fixed {
		avc_expect_tail_picture(mut compatible, sample, visible[index * size..(index + 1) * size],
			coded[index * coded_size..(index + 1) * coded_size])!
	}
}
