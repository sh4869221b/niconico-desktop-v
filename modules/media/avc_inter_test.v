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
	data := os.read_bytes(os.join_path(dir, 'motion.mp4'))!
	fragments := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
	if fragments.len != 3 {
		return error('expected one fMP4 fragment for each of three pictures')
	}
	init := parse_init(data[..fragments[0].start])!
	mut sequence := []Sample{}
	for i, moof in fragments {
		end := if i + 1 < fragments.len { fragments[i + 1].start } else { data.len }
		samples := demux_fragment(init, data[moof.start..end])!
		if samples.len != 1 {
			return error('expected one sample in each AVC fixture fragment')
		}
		sequence << samples[0]
	}
	return init.tracks[0], sequence, os.read_bytes(os.join_path(dir, 'motion.yuv'))!
}

fn inter_pixels(frame VideoFrame) []u8 {
	mut result := frame.y.clone()
	result << frame.cb
	result << frame.cr
	return result
}

fn test_avc_inter_matches_moving_reference_sequence() ! {
	track, samples, expected := inter_fixture()!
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
			assert changed == [2304, 2208]![i - 1]
		}
	}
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
	decoder.reference = AvcReference{
		...stored
		frame: VideoFrame{
			...stored.frame
			cb: []u8{}
		}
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
	expect_inter_error(mut decoder, inter_sample(template, 0x41, header + '1010'), 'only AVC P_Skip and P_L0_16x16 macroblocks are supported')
	expect_inter_error(mut decoder, inter_sample(template, 0x41, header + '1111010'),
		'AVC P residual coefficients are unsupported')
	for dx in ['010', '0001000'] { // quarter-luma shifts 1 and 4.
		expect_inter_error(mut decoder, inter_sample(template, 0x41, header + '11' + dx + '11'),
			'AVC subpixel luma or chroma motion is unsupported')
	}
	expect_inter_error(mut decoder, inter_sample(template, 0x41, header + '11' + '000010001' + '11'),
		'AVC reference motion would require picture edge extension') // -2 at the left edge.
	expect_inter_error(mut decoder, inter_sample(template, 0x41, '11100010001111'), 'AVC inter deblocking is unsupported; disable it on P slices')
	expect_inter_error(mut decoder, inter_sample(template, 0x41, '11100011010'), 'AVC P slice must use one active reference')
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
	// In the rightmost column, C falls back to upper-left. Both components
	// of the result are medians, with no dependence on the current vector.
	assert avc_motion_predict(vectors, 5, 3, false) == AvcMotion{
		x: 8
		y: 56
	}
	assert avc_motion_predict(vectors, 5, 3, true) == AvcMotion{
		x: 8
		y: 56
	}
	assert avc_motion_predict(vectors, 3, 3, false) == AvcMotion{
		x: 8
		y: 16
	}
	assert avc_motion_predict(vectors, 3, 3, true) == AvcMotion{} // no left
	assert avc_motion_predict(vectors, 1, 3, false) == vectors[0] // only A
	assert avc_motion_predict(vectors, 1, 3, true) == AvcMotion{} // no top
	assert avc_motion_predict(vectors, 1, 1, false) == vectors[0] // only B
	mut with_zero_neighbor := vectors.clone()
	with_zero_neighbor[4] = AvcMotion{}
	assert avc_motion_predict(with_zero_neighbor, 5, 3, true) == AvcMotion{}
}
