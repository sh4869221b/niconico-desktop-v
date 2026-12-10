module media

import encoding.binary
import os

fn inter_fixture() !(Track, []Sample, []u8) {
	configured := os.getenv('NICO_AVC_INTER_TESTDATA')
	dir := if configured == '' {
		os.join_path(os.dir(@FILE), 'testdata', 'avc_inter')
	} else {
		configured
	}
	track, sequence := inter_fixture_samples(os.join_path(dir, 'motion.mp4'), 3, 1)!
	return track, sequence, os.read_bytes(os.join_path(dir, 'motion.yuv'))!
}

fn inter_fixture_samples(path string, expected_fragments int, samples_per_fragment int) !(Track, []Sample) {
	data := os.read_bytes(path)!
	fragments := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
	if fragments.len != expected_fragments {
		return error('unexpected number of fMP4 fixture fragments')
	}
	init := parse_init(data[..fragments[0].start])!
	mut sequence := []Sample{}
	for i, moof in fragments {
		end := if i + 1 < fragments.len { fragments[i + 1].start } else { data.len }
		samples := demux_fragment(init, data[moof.start..end])!
		if samples.len != samples_per_fragment {
			return error('unexpected number of samples in an AVC fixture fragment')
		}
		sequence << samples
	}
	return init.tracks[0], sequence
}

fn fractional_fixture_dir() string {
	configured := os.getenv('NICO_AVC_FRACTIONAL_TESTDATA')
	return if configured == '' {
		os.join_path(os.dir(@FILE), 'testdata', 'avc_inter_fractional')
	} else {
		configured
	}
}

fn inter_pixels(frame VideoFrame) []u8 {
	mut result := frame.y.clone()
	result << frame.cb
	result << frame.cr
	return result
}

fn verify_inter_motion_sequence(track Track, samples []Sample, expected []u8, transitions [2]int) ! {
	mut decoder := new_avc_decoder(track)!
	size := 96 * 32 * 3 / 2
	assert expected.len == size * samples.len
	for i, sample in samples {
		frame := decoder.decode(sample)!
		assert frame.width == 96
		assert frame.height == 32
		assert frame.pts == sample.pts
		assert frame.timescale == sample.timescale
		got := inter_pixels(frame)
		assert got == expected[i * size..(i + 1) * size]
		if i > 0 {
			previous := expected[(i - 1) * size..i * size]
			mut changed := 0
			for j, pixel in got {
				if pixel != previous[j] {
					changed++
				}
			}
			assert changed == transitions[i - 1]
		}
	}
}

fn test_avc_inter_matches_moving_reference_sequence() ! {
	track, samples, expected := inter_fixture()!
	verify_inter_motion_sequence(track, samples, expected, [2304, 2208]!)!
}

fn test_avc_inter_matches_encoder_fractional_motion() ! {
	dir := fractional_fixture_dir()
	track, samples := inter_fixture_samples(os.join_path(dir, 'motion.mp4'), 3, 1)!
	expected := os.read_bytes(os.join_path(dir, 'motion.yuv'))!
	verify_inter_motion_sequence(track, samples, expected, [2304, 2272]!)!
}

fn expect_inter_error(mut decoder AvcDecoder, sample Sample, message string) {
	if _ := decoder.decode(sample) {
		assert false, message
	} else {
		assert err.msg() == message
	}
}

fn test_avc_inter_preserves_history_after_errors_and_resets_on_idr() ! {
	track, samples, expected := inter_fixture()!
	mut decoder := new_avc_decoder(track)!
	expect_inter_error(mut decoder, samples[1], 'AVC P picture needs a decoded reference')
	first := decoder.decode(samples[0])!
	expect_inter_error(mut decoder, samples[2], 'AVC P frame_num does not follow its reference')

	mut extra := samples[1].data.clone()
	extra << u8(0x80)
	binary.big_endian_put_u32(mut extra, u32(extra.len - 4))
	expect_inter_error(mut decoder, Sample{ ...samples[1], data: extra }, 'extra data after AVC RBSP')

	second := decoder.decode(samples[1])!
	expect_inter_error(mut decoder, samples[1], 'AVC P frame_num does not follow its reference')
	third := decoder.decode(samples[2])!
	mut decoded := inter_pixels(first)
	decoded << inter_pixels(second)
	decoded << inter_pixels(third)
	assert decoded == expected

	stored := decoder.reference or { return error('missing stored reference after P picture') }
	mut damaged := stored.frames
	damaged[0] = VideoFrame{
		...stored.frames[0]
		cb: []u8{}
	}
	decoder.reference = AvcReference{
		...stored
		frames: damaged
	}
	rbsp := '11100110001010' + '0001101' // P frame 3, all 12 MBs skipped.
	expect_inter_error(mut decoder, inter_sample(samples[2], 0x41, rbsp), 'invalid stored AVC reference plane geometry')

	assert inter_pixels(decoder.decode(samples[0])!) == inter_pixels(first)
	assert inter_pixels(decoder.decode(samples[1])!) == inter_pixels(second)
	assert inter_pixels(decoder.decode(samples[2])!) == inter_pixels(third)
}

fn inter_nal_with_rbsp(template Sample, header u8, rbsp []u8) Sample {
	mut data := []u8{len: 4}
	data << header
	mut zeros := 0
	for byte in rbsp {
		if zeros == 2 && byte <= 3 {
			data << u8(3)
			zeros = 0
		}
		data << byte
		zeros = if byte == 0 { zeros + 1 } else { 0 }
	}
	binary.big_endian_put_u32(mut data, u32(data.len - 4))
	return Sample{
		...template
		data: data
	}
}

// Include the stop bit and zero byte alignment.
fn inter_sample(template Sample, header u8, body string) Sample {
	bits := body + '1'
	mut rbsp := []u8{len: (bits.len + 7) / 8}
	for i, bit in bits {
		if bit == `1` {
			rbsp[i / 8] |= u8(1) << (7 - i % 8)
		}
	}
	return inter_nal_with_rbsp(template, header, rbsp)
}

fn test_avc_inter_rejects_formats_outside_the_subset() ! {
	track, samples, _ := inter_fixture()!
	mut decoder := new_avc_decoder(track)!
	decoder.decode(samples[0])!

	// first_mb=0, P slice, PPS 0, frame_num=1; no list override or marking,
	// no QP delta, deblocking disabled.
	header := '11100010001010'
	template := samples[1]
	expect_inter_error(mut decoder, inter_sample(template, 0x41, header + '0001110'),
		'AVC P skip run exceeds picture') // 13 skips in a 12-MB picture.
	for mb_type in ['00100', '00101', '00110'] { // P_8x8, P_8x8ref0, I_NxN.
		expect_inter_error(mut decoder, inter_sample(template, 0x41, header + '1' + mb_type),
			'unsupported AVC P macroblock type')
	}
	// Exp-Golomb codeNum 48 is beyond the Inter coded-pattern table.
	expect_inter_error(mut decoder, inter_sample(template, 0x41, header + '1111' + '00000110001'),
		'invalid AVC P coded block pattern')
	// Announcing residual is insufficient if the residual bits are absent.
	expect_inter_error(mut decoder, inter_sample(template, 0x41, header + '1111010'),
		'truncated or invalid codec bit field')
	dy := '0'.repeat(9) + '1' + '0'.repeat(9) // +256 quarter-luma units at Level 1.
	expect_inter_error(mut decoder, inter_sample(template, 0x41, header + '111' + dy + '1'),
		'AVC motion vector exceeds level or VUI limits')
	// A valid first half must not hide failure while reading the second half.
	expect_inter_error(mut decoder, inter_sample(template, 0x41, header + '1010' + '111' + dy),
		'AVC motion vector exceeds level or VUI limits')
	if _ := decoder.decode(inter_sample(template, 0x41, header + '1010' + '11' + '0'.repeat(8))) {
		assert false, 'accepted a truncated second partition'
	}
	dx := '0'.repeat(16) + '1' + '0'.repeat(16) // +32768, outside MVD syntax range.
	expect_inter_error(mut decoder, inter_sample(template, 0x41, header + '11' + dx + '11'),
		'AVC motion vector difference is outside the supported range')
	deblock_header := '11100010001' // Through slice_qp_delta, before deblocking syntax.
	expect_inter_error(mut decoder, inter_sample(template, 0x41, deblock_header + '00100'),
		'invalid AVC disable_deblocking_filter_idc') // idc=3.
	expect_inter_error(mut decoder, inter_sample(template, 0x41, deblock_header + '1' + '0001110' +
		'1'), 'invalid AVC deblocking offsets') // Alpha div2=+7.
	expect_inter_error(mut decoder, inter_sample(template, 0x41, deblock_header + '011' + '1' +
		'0001111'), 'invalid AVC deblocking offsets') // idc=2, beta div2=-7.
	expect_inter_error(mut decoder, inter_sample(template, 0x41, '11100011010'), 'AVC P active reference count exceeds the sequence budget')
	expect_inter_error(mut decoder, inter_sample(template, 0x41, '111000101'), 'AVC reference list modifications are unsupported')
	expect_inter_error(mut decoder, inter_sample(template, 0x41, '1110001001'), 'AVC adaptive reference marking is unsupported')
	expect_inter_error(mut decoder, inter_sample(template, 0x01, header), 'unsupported or invalid AVC NAL unit')
	decoder.decode(samples[1])! // All rejected candidates were frame 1.
}

fn test_avc_inter_rejects_long_term_idr_without_replacing_reference() ! {
	track, samples, _ := inter_fixture()!
	mut decoder := new_avc_decoder(track)!
	decoder.decode(samples[0])!
	nal := avc_sample_nal(samples[0], decoder.length_size)!
	mut rbsp := nal_rbsp(nal, 5)!
	mut r := Bits{
		data: rbsp
	}
	r.ue()! // first_mb
	r.ue()! // slice_type
	r.ue()! // PPS
	r.read(decoder.sps.frame_bits)!
	r.ue()! // idr_pic_id
	r.read(1)! // no_output_of_prior_pics_flag
	rbsp[r.pos / 8] |= u8(1) << (7 - r.pos % 8)
	bad := inter_nal_with_rbsp(samples[0], nal[0], rbsp)
	expect_inter_error(mut decoder, bad, 'AVC long-term reference pictures are unsupported')
	decoder.decode(samples[1])!
}

fn test_avc_inter_frame_number_wraps() ! {
	track, samples, _ := inter_fixture()!
	mut decoder := new_avc_decoder(track)!
	original := inter_pixels(decoder.decode(samples[0])!)
	assert decoder.sps.frame_bits == 4
	for i in 1 .. 18 {
		mut number := ''
		for shift in [3, 2, 1, 0] {
			number += if ((i % 16) >> shift) & 1 != 0 { '1' } else { '0' }
		}
		rbsp := '111' + number + '0001010' + '0001101' // 12 skips.
		frame := decoder.decode(inter_sample(samples[1], 0x41, rbsp))!
		assert inter_pixels(frame) == original
	}
}

fn test_avc_inter_motion_predicts_from_available_neighbors() {
	vectors := [
		AvcMotion{
			x: 32
			y: 16
		},
		AvcMotion{
			x: 8
			y: 56
		},
		AvcMotion{
			x: -8
			y: 64
		},
		AvcMotion{
			x: -8
			y: 32
		},
		AvcMotion{
			x: 24
			y: 16
		},
		AvcMotion{},
	]
	mut grid := avc_motion_grid(3, 2)
	for mb in 0 .. 5 {
		grid.store(avc_p_partition(mb, 3, 0, 0), vectors[mb])
	}
	right := avc_p_partition(5, 3, 0, 0)
	left := avc_p_partition(3, 3, 0, 0)
	top := avc_p_partition(1, 3, 0, 0)
	// In the rightmost column, C falls back to upper-left. Both components
	// of the result are medians, with no dependence on the current vector.
	assert grid.predict(right, false, 0) == AvcMotion{
		x: 8
		y: 56
	}
	assert grid.predict(right, true, 0) == AvcMotion{
		x: 8
		y: 56
	}
	assert grid.predict(left, false, 0) == AvcMotion{
		x: 8
		y: 16
	}
	assert grid.predict(left, true, 0) == AvcMotion{} // no left
	// For a top-row macroblock, the only candidate is A.
	mut top_grid := avc_motion_grid(3, 1)
	top_grid.store(avc_p_partition(0, 3, 0, 0), vectors[0])
	assert top_grid.predict(top, false, 0) == vectors[0]
	assert top_grid.predict(top, true, 0) == AvcMotion{}
	mut one_column := avc_motion_grid(1, 2)
	one_column.store(avc_p_partition(0, 1, 0, 0), vectors[0])
	assert one_column.predict(avc_p_partition(1, 1, 0, 0), false, 0) == vectors[0] // only B
	grid.store(avc_p_partition(4, 3, 0, 0), AvcMotion{})
	assert grid.predict(right, true, 0) == AvcMotion{}
}

fn test_avc_inter_partition_motion_prefers_the_directional_neighbor() {
	a := AvcMotion{
		x: 4
		y: 24
	}
	b := AvcMotion{
		x: 20
		y: 4
	}
	c := AvcMotion{
		x: 28
		y: 32
	}
	mut grid := avc_motion_grid(3, 2)
	grid.store(avc_p_partition(0, 3, 0, 0), c)
	grid.store(avc_p_partition(1, 3, 0, 0), b)
	grid.store(avc_p_partition(2, 3, 0, 0), c)
	grid.store(avc_p_partition(3, 3, 1, 0), AvcMotion{ x: 1 })
	grid.store(avc_p_partition(3, 3, 1, 1), a)
	top := avc_p_partition(4, 3, 1, 0)
	assert grid.predict(top, false, 0) == b
	grid.store(top, b)
	assert grid.predict(avc_p_partition(4, 3, 1, 1), false, 0) == a
	assert grid.predict(avc_p_partition(4, 3, 2, 0), false, 0) == AvcMotion{
		x: 1
	}
	assert grid.predict(avc_p_partition(4, 3, 2, 1), false, 0) == c

	// Right edge: C is outside the picture. D uses the upper MB's left half.
	mut edge := avc_motion_grid(2, 2)
	edge.store(avc_p_partition(1, 2, 2, 0), c)
	edge.store(avc_p_partition(1, 2, 2, 1), b)
	edge.store(avc_p_partition(3, 2, 2, 0), a)
	assert edge.predict(avc_p_partition(3, 2, 2, 1), false, 0) == c

	// At the left edge B belongs to the earlier partition of this same MB.
	// C points into the next MB, so it remains unavailable until decoded.
	mut first := avc_motion_grid(2, 1)
	first.store(avc_p_partition(0, 2, 1, 0), AvcMotion{ x: -7, y: 3 })
	assert first.predict(avc_p_partition(0, 2, 1, 1), false, 0) == AvcMotion{
		x: -7
		y: 3
	}
}

fn test_avc_inter_skip_uses_the_adjacent_parts_of_split_neighbors() {
	mut grid := avc_motion_grid(3, 2)
	grid.store(avc_p_partition(1, 3, 1, 0), AvcMotion{})
	grid.store(avc_p_partition(1, 3, 1, 1), AvcMotion{ x: 20, y: 4 })
	grid.store(avc_p_partition(2, 3, 0, 0), AvcMotion{ x: 28, y: 32 })
	grid.store(avc_p_partition(3, 3, 2, 0), AvcMotion{})
	left := avc_p_partition(3, 3, 2, 1)
	grid.store(left, AvcMotion{ x: 4, y: 24 })
	current := avc_p_partition(4, 3, 0, 0)
	assert grid.predict(current, true, 0) == AvcMotion{
		x: 20
		y: 24
	}
	grid.store(left, AvcMotion{})
	assert grid.predict(current, true, 0) == AvcMotion{}
}

fn test_avc_inter_fractional_phases_match_reference() ! {
	case_count := 68
	dir := fractional_fixture_dir()
	track, samples := inter_fixture_samples(os.join_path(dir, 'phases.mp4'), case_count,
		2)!
	raw := os.read_bytes(os.join_path(dir, 'phases.yuv'))!
	mut decoder := new_avc_decoder(track)!
	reference := inter_pixels(decoder.decode(samples[0])!)
	frame_size := 384
	assert raw.len == case_count * frame_size
	assert reference.len == frame_size
	for i in 0 .. case_count {
		if i != 0 {
			assert inter_pixels(decoder.decode(samples[2 * i])!) == reference
		}
		frame := decoder.decode(samples[2 * i + 1])!
		expected := raw[i * frame_size..(i + 1) * frame_size]
		assert inter_pixels(frame) == expected, 'fractional vector ${i}'
		assert frame.pts == samples[2 * i + 1].pts
	}
	// The zero vector is the 37th case. Other cases include nonzero motion
	// with both signs as well as vectors fully outside the picture.
	assert raw[36 * frame_size..37 * frame_size] == reference
	assert raw[(case_count - 1) * frame_size..] != reference
}

fn test_avc_inter_rejects_motion_forbidden_by_vui() ! {
	dir := fractional_fixture_dir()
	track, samples := inter_fixture_samples(os.join_path(dir, 'phases.mp4'), 68, 2)!
	avcc := os.read_bytes(os.join_path(dir, 'restricted.avcc'))!
	mut decoder := new_avc_decoder(Track{ ...track, config: avcc })!
	first := inter_pixels(decoder.decode(samples[0])!)
	// The vector (-4,-4) reaches outside, and (+1,0) needs outside six-tap
	// inputs even at an otherwise in-picture fractional position.
	for index in [1, 75] {
		expect_inter_error(mut decoder, samples[index], 'AVC reference taps exceed picture boundaries forbidden by the VUI')
	}
	header := '11100010001010'
	positive_eight := '000010000' // Positive VUI bound is exclusive.
	expect_inter_error(mut decoder, inter_sample(samples[1], 0x41, header + '11' + positive_eight +
		'11'), 'AVC motion vector exceeds level or VUI limits')
	assert inter_pixels(decoder.decode(samples[73])!) == first // Zero is still allowed.
}

fn test_avc_inter_negative_motion_phases() {
	for scale in [4, 8] {
		base, phase := avc_motion_phase(-1, scale)
		assert base == -1
		assert phase == scale - 1
		before, boundary := avc_motion_phase(-scale, scale)
		assert before == -1
		assert boundary == 0
		next, fraction := avc_motion_phase(-scale - 1, scale)
		assert next == -2
		assert fraction == scale - 1
	}
}

fn test_avc_inter_six_tap_matches_clipped_reference() {
	width, height := 17, 13
	for alternate in [false, true] {
		samples := []u8{len: width * height, init: if alternate {
			u8((index + index / width) % 2 * 255)
		} else {
			u8((index * index + 17 * index + 91) % 256)
		}}
		plane := AvcReferencePlane{ samples: samples, width: width, height: height }
		for direction in [AvcMotion{ x: 1 }, AvcMotion{ y: 1 }] {
			for y in -3 .. height + 3 {
				for x in -3 .. width + 3 {
					mut reference := 0
					for i, weight in avc_half_taps {
						offset := i - 2
						reference += weight * plane.at(x + offset * direction.x,
							y + offset * direction.y)
					}
					assert plane.half_raw(x, y, direction.x, direction.y) == reference
				}
			}
		}
	}
}

fn test_avc_inter_chroma_block_matches_clipped_bilinear() ! {
	width, height := 23, 19
	plane := AvcReferencePlane{
		samples: []u8{len: width * height, init: u8((index * index + 23 * index + 91) % 256)}
		width:   width
		height:  height
	}
	for y in [-1, 0, 5, height - 5, height - 4] {
		for x in [-1, 0, 4, width - 5, width - 4] {
			part := AvcPartition{ x: x + 1, y: y + 1, width: 4, height: 4 }
			for fy in 0 .. 8 {
				for fx in 0 .. 8 {
					mut actual := []u8{len: 31, init: 0xa5}
					mut expected := actual.clone()
					for row in 0 .. part.height {
						for col in 0 .. part.width {
							expected[3 + row * 7 + col] = u8(plane.chroma(x + col, y + row, fx, fy))
						}
					}
					avc_predict_plane_into(plane, part, AvcMotion{ x: fx - 8, y: fy - 8 },
						true, true, 3, 7, mut actual)!
					assert actual == expected
				}
			}
		}
	}
	part := AvcPartition{ x: width - 4, y: height - 4, width: 4, height: 4 }
	mut output := []u8{len: 16, init: 0xa5}
	if _ := avc_predict_plane_into(plane, part, AvcMotion{ x: 1 }, true, false, 0, 4,
		mut output) {
		assert false, 'accepted a forbidden chroma tap'
	}
	assert output == []u8{len: 16, init: 0xa5}
}

fn residual_fixture_dir() string {
	configured := os.getenv('NICO_AVC_RESIDUAL_TESTDATA')
	return if configured == '' {
		os.join_path(os.dir(@FILE), 'testdata', 'avc_inter_residual')
	} else {
		configured
	}
}

fn count_inter_changes(a []u8, b []u8) int {
	mut count := 0
	for i, value in a {
		if value != b[i] {
			count++
		}
	}
	return count
}

fn test_avc_inter_matches_encoded_residual_and_zero_residual_control() ! {
	dir := residual_fixture_dir()
	track, samples := inter_fixture_samples(os.join_path(dir, 'residual.mp4'), 3, 1)!
	expected := os.read_bytes(os.join_path(dir, 'residual.yuv'))!
	mut decoder := new_avc_decoder(track)!
	first := decoder.decode(samples[0])!
	// Every reference plane is spatially constant. Predictor-only sampling
	// gives the same value for any MV, so four skips give the exact control.
	mut control_decoder := new_avc_decoder(track)!
	control_decoder.decode(samples[0])!
	control := control_decoder.decode(inter_sample(samples[1], 0x41, '11100010001010' + '00101'))!
	assert control.y == []u8{len: 1024, init: 96}
	assert control.cb == []u8{len: 256, init: 128}
	assert control.cr == []u8{len: 256, init: 160}

	// Keep the declared NAL size consistent to reach the slice/residual parser.
	candidate := samples[1]
	for size in 5 .. candidate.data.len {
		mut truncated := candidate.data[..size].clone()
		binary.big_endian_put_u32(mut truncated, u32(size - 4))
		if _ := decoder.decode(Sample{ ...candidate, data: truncated }) {
			assert false, 'accepted a proper prefix of a residual picture'
		}
	}
	mut extra := candidate.data.clone()
	extra << u8(0x80)
	binary.big_endian_put_u32(mut extra, u32(extra.len - 4))
	expect_inter_error(mut decoder, Sample{ ...candidate, data: extra }, 'extra data after AVC RBSP')

	second := decoder.decode(candidate)!
	third := decoder.decode(samples[2])!
	assert count_inter_changes(second.y, control.y) == 121
	assert count_inter_changes(second.cb, control.cb) == 28
	assert count_inter_changes(second.cr, control.cr) == 28
	assert inter_pixels(third) == inter_pixels(second)
	mut actual := inter_pixels(first)
	actual << inter_pixels(second)
	actual << inter_pixels(third)
	assert actual == expected
	assert second.pts == samples[1].pts
	assert third.pts == samples[2].pts
}

fn test_avc_inter_rejects_invalid_residual_metadata() ! {
	track, samples, _ := inter_fixture()!
	mut decoder := new_avc_decoder(track)!
	decoder.decode(samples[0])!
	header := '11100010001010' + '1111' // Frame 1, explicit macroblock, zero MVDs.
	expect_inter_error(mut decoder, inter_sample(samples[1], 0x41, header + '011' + '00000110100'),
		'invalid AVC macroblock QP delta') // +26.
	expect_inter_error(mut decoder, inter_sample(samples[1], 0x41, header + '011' + '1' + '1111'),
		'AVC P coded luma group has no nonzero coefficients')
	expect_inter_error(mut decoder, inter_sample(samples[1], 0x41, header + '010' + '1' + '0101'),
		'AVC P coded chroma DC has no nonzero coefficients')
	expect_inter_error(mut decoder, inter_sample(samples[1], 0x41, header + '00111' + '1' + '0101' +
		'11111111'), 'AVC P coded chroma AC has no nonzero coefficients')
	decoder.decode(samples[1])!
}

fn test_avc_inter_residual_clips_predicted_pixels() ! {
	// QP 36 maps a single luma DC level of +1/-1 to a residual of +10/-10.
	// One coded group: first block has the level, the other three have zero.
	for sign_byte in [u8(0b01011110), 0b01111110] {
		positive := sign_byte == 0b01011110
		initial := if positive { u8(250) } else { u8(5) }
		clipped := if positive { u8(255) } else { u8(0) }
		mut plane := avc_plane(1, 1, 16)
		plane.pixels = []u8{len: 256, init: initial}
		mut r := Bits{
			data: [sign_byte]
		}
		assert plane.add_inter_residual(mut r, 0, 0, 1, [16]int{}, 36)! == 1
		assert r.pos == 7
		assert plane.counts[0] == 1
		assert plane.counts[1] == 0
		for y in 0 .. 16 {
			for x in 0 .. 16 {
				assert plane.pixels[y * 16 + x] == if x < 4 && y < 4 {
					clipped
				} else {
					initial
				}
			}
		}
	}
}

fn test_avc_inter_qp_deltas_wrap_and_update_reference() ! {
	dir := residual_fixture_dir()
	track, samples := inter_fixture_samples(os.join_path(dir, 'qp.mp4'), 3, 1)!
	expected := os.read_bytes(os.join_path(dir, 'qp.yuv'))!
	baseline := os.read_bytes(os.join_path(dir, 'residual.yuv'))!
	mut decoder := new_avc_decoder(track)!
	// The authored QP deltas are +25, +12 and -26. With slice QP 22,
	// the explicit macroblocks use 47, 7 and 33.
	first := decoder.decode(samples[0])!
	second := decoder.decode(samples[1])!
	third := decoder.decode(samples[2])!
	mut actual := inter_pixels(first)
	size := actual.len
	assert inter_pixels(second) != baseline[size..2 * size]
	assert inter_pixels(third) == inter_pixels(second)
	actual << inter_pixels(second)
	actual << inter_pixels(third)
	assert actual == expected
}

fn test_avc_inter_residual_crosses_macroblock_rows() ! {
	dir := residual_fixture_dir()
	track, samples := inter_fixture_samples(os.join_path(dir, 'texture.mp4'), 3, 1)!
	expected := os.read_bytes(os.join_path(dir, 'texture.yuv'))!
	mut decoder := new_avc_decoder(track)!
	frame_size := 64 * 32 * 3 / 2
	assert expected.len == 3 * frame_size
	for i, sample in samples {
		frame := decoder.decode(sample)!
		assert frame.width == 64
		assert frame.height == 32
		assert inter_pixels(frame) == expected[i * frame_size..(i + 1) * frame_size]
	}
}

fn inter_deblock_fixture_dir() string {
	configured := os.getenv('NICO_AVC_INTER_DEBLOCK_TESTDATA')
	return if configured == '' {
		os.join_path(os.dir(@FILE), 'testdata', 'avc_inter_deblock')
	} else {
		configured
	}
}

fn test_avc_inter_deblock_matches_reference_and_filters_future_reference() ! {
	dir := inter_deblock_fixture_dir()
	track, samples := inter_fixture_samples(os.join_path(dir, 'residual.mp4'), 3, 1)!
	control_track, control := inter_fixture_samples(os.join_path(dir, 'control.mp4'),
		3, 1)!
	expected := os.read_bytes(os.join_path(dir, 'residual.yuv'))!
	expected_control := os.read_bytes(os.join_path(dir, 'control.yuv'))!
	mut decoder := new_avc_decoder(track)!
	mut unfiltered := new_avc_decoder(control_track)!
	assert control_track.config == track.config
	assert control[0].data == samples[0].data
	assert control[2].data == samples[2].data
	assert control[1].data.len == samples[1].data.len
	assert count_inter_changes(control[1].data, samples[1].data) == 2

	size := 64 * 16 * 3 / 2
	assert expected.len == 3 * size
	assert expected_control.len == 3 * size
	for i, sample in samples {
		if i == 1 {
			// A P picture with filtering enabled must still roll back on invalid trailing data.
			mut extra := sample.data.clone()
			extra << u8(0x80)
			binary.big_endian_put_u32(mut extra, u32(extra.len - 4))
			expect_inter_error(mut decoder, Sample{ ...sample, data: extra }, 'extra data after AVC RBSP')
		}
		actual := decoder.decode(sample)!
		off := unfiltered.decode(control[i])!
		assert inter_pixels(actual) == expected[i * size..(i + 1) * size]
		assert inter_pixels(off) == expected_control[i * size..(i + 1) * size]
		if i > 0 {
			assert count_inter_changes(actual.y, off.y) == 63
			assert count_inter_changes(actual.cb, off.cb) == 2
			assert count_inter_changes(actual.cr, off.cr) == 2
		}
	}
	assert expected[size..2 * size] == expected[2 * size..]
	assert expected_control[size..2 * size] == expected_control[2 * size..]
}

fn test_avc_inter_deblock_matches_reference_with_motion_and_nonzero_offsets() ! {
	dir := inter_deblock_fixture_dir()
	track, samples := inter_fixture_samples(os.join_path(dir, 'motion.mp4'), 3, 1)!
	expected := os.read_bytes(os.join_path(dir, 'motion.yuv'))!
	mut decoder := new_avc_decoder(track)!
	size := 96 * 32 * 3 / 2
	assert expected.len == size * samples.len
	for i, sample in samples {
		assert inter_pixels(decoder.decode(sample)!) == expected[i * size..(i + 1) * size]
	}
}

fn test_avc_inter_deblock_uses_the_same_edges_for_idc_two_or_inferred_zero() ! {
	dir := inter_deblock_fixture_dir()
	track, samples := inter_fixture_samples(os.join_path(dir, 'residual.mp4'), 3, 1)!
	expected := os.read_bytes(os.join_path(dir, 'residual.yuv'))!
	mut decoder := new_avc_decoder(track)!
	decoder.decode(samples[0])!
	reference := decoder.reference or { return error('missing IDR reference') }
	sample := samples[1]
	nal := avc_sample_nal(sample, decoder.length_size)!
	raw := nal_rbsp(nal, 1)!
	mut ascii := []u8{cap: raw.len * 8}
	for byte in raw {
		for bit in 0 .. 8 {
			ascii << (`0` + ((byte >> (7 - bit)) & 1))
		}
	}
	bits := ascii.bytestr().trim_right('0')
	// The generated P header has idc=0 and both offsets zero. Strip its
	// stop bit because inter_sample writes a newly aligned RBSP ending.
	assert bits[15..18] == '111'
	prefix := bits[..15]
	payload := bits[18..bits.len - 1]
	size := 64 * 16 * 3 / 2

	idc_two := inter_sample(sample, nal[0], prefix + '01111' + payload)
	assert inter_pixels(decoder.decode(idc_two)!) == expected[size..2 * size]

	inferred := inter_sample(sample, nal[0], prefix + payload)
	inferred_nal := avc_sample_nal(inferred, decoder.length_size)!
	pps := Pps{
		...decoder.pps
		deblocking_flag: false
	}
	assert inter_pixels(avc_p_picture(inferred_nal, inferred, decoder.sps, pps, reference)!.frame) == expected[size..2 * size]
}

fn test_avc_inter_boundary_strength_uses_luma_coefficients_and_motion_components() {
	picture := AvcDeblockPicture{
		luma_counts:  [u8(0), 0, 0, 0, 1]
		motion_cells: [
			AvcMotionCell{
				ready: true
			},
			AvcMotionCell{
				ready:  true
				vector: AvcMotion{
					x: 3
					y: -3
				}
			},
			AvcMotionCell{
				ready:  true
				vector: AvcMotion{
					x: -4
				}
			},
			AvcMotionCell{
				ready:  true
				vector: AvcMotion{
					y: -4
				}
			},
			AvcMotionCell{
				ready: true
			},
		]
	}
	assert picture.strength(0, 0, 0, 1) == 0
	assert picture.strength(0, 1, 0, 1) == 0
	assert picture.strength(0, 0, 0, 2) == 1 // Internal edge between partitions.
	assert picture.strength(0, 1, 0, 3) == 1
	assert picture.strength(0, 1, 4, 3) == 2
	assert picture.strength(0, 0, 1, 4) == 2
}

fn test_avc_inter_weak_filter_uses_strength_specific_limits() {
	filter := AvcDeblock{}
	source := [u8(100), 100, 100, 100, 124, 124, 124, 124]
	mut luma := source.clone()
	filter.edge(mut luma, 4, 1, 1, 1, 40, 40, 0, false)
	assert luma == source
	filter.edge(mut luma, 4, 1, 1, 1, 40, 40, 1, false)
	assert luma == [u8(100), 100, 104, 106, 118, 120, 124, 124]
	luma = source.clone()
	filter.edge(mut luma, 4, 1, 1, 1, 40, 40, 2, false)
	assert luma == [u8(100), 100, 105, 107, 117, 119, 124, 124]
	mut chroma := source.clone()
	filter.edge(mut chroma, 4, 1, 1, 1, 40, 40, 1, true)
	assert chroma == [u8(100), 100, 100, 105, 119, 124, 124, 124]
	chroma = source.clone()
	filter.edge(mut chroma, 4, 1, 1, 1, 40, 40, 2, true)
	assert chroma == [u8(100), 100, 100, 106, 118, 124, 124, 124]
}

fn test_avc_inter_chroma_filter_uses_luma_segments_and_per_side_qps() {
	filter := AvcDeblock{}
	mut chroma := avc_plane(1, 1, 8)
	chroma.pixels = []u8{len: 64, init: if index % 8 < 4 { 100 } else { 124 }}
	chroma.counts[2] = 1 // Chroma-only coefficient on the bottom segment.
	mut luma_counts := []u8{len: 16}
	luma_counts[1] = 1 // Adjacent to luma x=8 and rows 0–3.
	mut luma := avc_plane(1, 1, 16)
	mut red := avc_plane(1, 1, 8)
	red.pixels = chroma.pixels.clone()
	filter.planes(mut luma, mut chroma, mut red, &AvcDeblockPicture{
		width:        1
		height:       1
		qps:          [u8(51)]
		luma_counts:  luma_counts
		motion_cells: []AvcMotionCell{len: 16, init: AvcMotionCell{
			ready: true
		}}
	}, 0)
	assert chroma.pixels == red.pixels
	for y in 0 .. 8 {
		assert chroma.pixels[y * 8 + 3] == if y < 2 {
			u8(105)
		} else {
			u8(100)
		}
		assert chroma.pixels[y * 8 + 4] == if y < 2 {
			u8(119)
		} else {
			u8(124)
		}
	}

	// Mapping each side gives QPC 0 and 39, average 20 and alpha 7. A
	// ten-level edge passes the threshold only if luma QPs are averaged first.
	mut unequal := avc_plane(2, 1, 8)
	source := []u8{len: 128, init: if index % 16 < 8 { 100 } else { 110 }}
	unequal.pixels = source.clone()
	mut grid := avc_motion_grid(2, 1)
	grid.store(avc_p_partition(0, 2, 0, 0), AvcMotion{})
	grid.store(avc_p_partition(1, 2, 0, 0), AvcMotion{ x: 4 })
	mut wide_luma := avc_plane(2, 1, 16)
	mut wide_red := avc_plane(2, 1, 8)
	wide_red.pixels = source.clone()
	filter.planes(mut wide_luma, mut unequal, mut wide_red, &AvcDeblockPicture{
		width:        2
		height:       1
		qps:          [u8(0), 51]
		luma_counts:  []u8{len: 32}
		motion_cells: grid.cells
	}, 0)
	assert unequal.pixels == source
	assert wide_red.pixels == source
}

fn inter_partitions_fixture_dir() string {
	configured := os.getenv('NICO_AVC_INTER_PARTITIONS_TESTDATA')
	return if configured == '' {
		os.join_path(os.dir(@FILE), 'testdata', 'avc_inter_partitions')
	} else {
		configured
	}
}

fn test_avc_inter_partitions_filter_internal_edges_and_keep_the_filtered_reference() ! {
	dir := inter_partitions_fixture_dir()
	track, samples := inter_fixture_samples(os.join_path(dir, 'partitions.mp4'), 3, 1)!
	off_track, off_samples := inter_fixture_samples(os.join_path(dir, 'control.mp4'),
		3, 1)!
	oracle := os.read_bytes(os.join_path(dir, 'partitions.yuv'))!
	off_oracle := os.read_bytes(os.join_path(dir, 'control.yuv'))!
	assert track.config == off_track.config
	assert samples[0].data == off_samples[0].data
	assert samples[2].data == off_samples[2].data
	mut decoder := new_avc_decoder(track)!
	mut off_decoder := new_avc_decoder(off_track)!
	size := 32 * 16 * 3 / 2
	assert oracle.len == 3 * size
	assert off_oracle.len == 3 * size
	for i, sample in samples {
		if i == 1 {
			// Preserve the declared length so the truncated slice reaches partition parsing.
			for length in 5 .. sample.data.len {
				mut short := sample.data[..length].clone()
				binary.big_endian_put_u32(mut short, u32(length - 4))
				if _ := decoder.decode(Sample{ ...sample, data: short }) {
					assert false, 'accepted a truncated split picture'
				}
			}
		}
		actual := decoder.decode(sample)!
		unfiltered := off_decoder.decode(off_samples[i])!
		assert inter_pixels(actual) == oracle[i * size..(i + 1) * size]
		assert inter_pixels(unfiltered) == off_oracle[i * size..(i + 1) * size]
		if i > 0 {
			assert count_inter_changes(actual.y, unfiltered.y) == 124
			assert count_inter_changes(actual.cb, unfiltered.cb) == 23
			assert count_inter_changes(actual.cr, unfiltered.cr) == 23
			// Interior p0 samples at the horizontal and vertical partition boundaries.
			assert unfiltered.y[7 * 32 + 5] == 47
			assert actual.y[7 * 32 + 5] == 48
			assert unfiltered.y[3 * 32 + 23] == 63
			assert actual.y[3 * 32 + 23] == 62
		}
	}
	assert oracle[size..2 * size] == oracle[2 * size..]
	assert off_oracle[size..2 * size] == off_oracle[2 * size..]
}

fn test_avc_inter_matches_both_partition_modes_from_libx264() ! {
	dir := inter_partitions_fixture_dir()
	track, samples := inter_fixture_samples(os.join_path(dir, 'encoder.mp4'), 3, 1)!
	oracle := os.read_bytes(os.join_path(dir, 'encoder.yuv'))!
	mut decoder := new_avc_decoder(track)!
	size := 64 * 32 * 3 / 2
	assert oracle.len == 3 * size
	first := decoder.decode(samples[0])!
	second := decoder.decode(samples[1])!
	third := decoder.decode(samples[2])!
	assert inter_pixels(first) == oracle[..size]
	assert inter_pixels(second) == oracle[size..2 * size]
	assert inter_pixels(third) == oracle[2 * size..]
	assert count_inter_changes(first.y, second.y) == 491
	assert count_inter_changes(first.cb, second.cb) == 124
	assert count_inter_changes(first.cr, second.cr) == 124
	assert inter_pixels(third) == inter_pixels(second)
}
