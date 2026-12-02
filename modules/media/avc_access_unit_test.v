module media

import encoding.binary
import os

fn avc_au_test_pack(nals [][]u8, length_size int) []u8 {
	mut data := []u8{}
	for nal in nals {
		for byte in 0 .. length_size {
			data << u8(nal.len >> (8 * (length_size - byte - 1)))
		}
		data << nal
	}
	return data
}

fn avc_au_test_sei_message(kind u8, payload []u8) []u8 {
	mut message := [kind]
	for _ in 0 .. payload.len / 255 {
		message << u8(255)
	}
	message << u8(payload.len % 255)
	message << payload
	return message
}

fn avc_au_test_sei(messages []u8) []u8 {
	mut nal := [u8(6)]
	mut zeros := 0
	for byte in messages {
		if zeros == 2 && byte <= 3 {
			nal << u8(3)
			zeros = 0
		}
		nal << byte
		zeros = if byte == 0 { zeros + 1 } else { 0 }
	}
	nal << u8(0x80)
	return nal
}

fn avc_au_test_reject(data []u8, message string) {
	if _ := avc_sample_nal(Sample{ data: data }, 4) {
		assert false, 'accepted invalid AVC access unit'
	} else {
		assert err.msg() == message
	}
}

fn test_avc_au_validates_metadata_without_changing_vcl_bytes() ! {
	vcl := [u8(0x65), 0x80]
	aud := [u8(9), 0xd0] // primary_pic_type 6 permits both I and P.
	short := avc_au_test_sei(avc_au_test_sei_message(5, []u8{len: 16, init: 0xa1}))
	for prefix in [1, 2, 4] {
		data := avc_au_test_pack([aud, short, vcl], prefix)
		assert avc_sample_nal(Sample{ data: data }, prefix)! == vcl
	}
	// Size 255 uses FF 00. Embedded 00 00 01 and 80 are user bytes.
	mut payload := []u8{len: 255, init: 0xa1}
	payload[16] = 0
	payload[17] = 0
	payload[18] = 1
	payload[19] = 0x80
	mut messages := avc_au_test_sei_message(5, payload)
	assert messages[..3] == [u8(5), 255, 0]
	messages << avc_au_test_sei_message(5, []u8{len: 16, init: 0x80})
	sei := avc_au_test_sei(messages)
	data := avc_au_test_pack([sei, short, vcl], 4)
	assert avc_sample_nal(Sample{ data: data }, 4)! == vcl
}

fn test_avc_au_rejects_bad_length_order_and_delimiter() {
	idr := [u8(0x65), 0x80]
	p := [u8(0x41), 0x80]
	aud := [u8(9), 0x10]
	sei := avc_au_test_sei(avc_au_test_sei_message(5, []u8{len: 16, init: 1}))
	avc_au_test_reject([u8(0), 0, 0], 'truncated AVC NAL length')
	for length in [[u8(0), 0, 0, 1], [u8(255), 255, 255, 255]] {
		avc_au_test_reject(length, 'invalid or truncated AVC NAL length')
	}
	avc_au_test_reject(avc_au_test_pack([sei], 4), 'AVC access unit is missing its slice NAL')
	for tail in [idr, sei, aud] {
		avc_au_test_reject(avc_au_test_pack([idr, tail], 4), 'AVC access unit must end with its single slice NAL')
	}
	for first in [aud, sei] {
		avc_au_test_reject(avc_au_test_pack([first, aud, idr], 4), 'AVC access unit delimiter must be first')
	}
	avc_au_test_reject(avc_au_test_pack([aud, p], 4), 'AVC access unit delimiter excludes the picture type')
	avc_au_test_reject(avc_au_test_pack([[u8(9), 0x70], idr], 4), 'AVC access unit delimiter excludes the picture type')
	for bad in [[u8(9), 0x11], [u8(0x29), 0x10], [u8(9), 0x10, 0x80]] {
		avc_au_test_reject(avc_au_test_pack([bad, idr], 4), 'invalid AVC access unit delimiter')
	}
	avc_au_test_reject(avc_au_test_pack([[u8(0x89), 0x10], idr], 4), 'invalid AVC forbidden_zero_bit')
	avc_au_test_reject(avc_au_test_pack([[u8(0x67), 0x80], idr], 4), 'unsupported AVC access unit NAL type')
}

fn test_avc_au_rejects_unknown_malformed_and_oversize_sei() {
	vcl := [u8(0x65), 0x80]
	valid := avc_au_test_sei_message(5, []u8{len: 16, init: 0xa1})
	for kind in [u8(0), 1, 4, 6, 200] {
		mut messages := valid.clone()
		messages << avc_au_test_sei_message(kind, [u8(0xc0)])
		avc_au_test_reject(avc_au_test_pack([avc_au_test_sei(messages), vcl], 4), 'unsupported AVC SEI payload type ${kind}')
	}
	bad_sei := {
		'invalid AVC SEI NAL header':                      [u8(0x26), 0x80]
		'invalid AVC SEI RBSP trailing bits or empty SEI': [u8(6), 0x80]
		'invalid AVC emulation-prevention byte':           [u8(6), 5, 16, 0, 0, 3, 4, 0x80]
		'truncated AVC SEI type or size':                  [u8(6), 5, 255, 0x80]
		'truncated AVC SEI payload':                       [u8(6), 5, 16, 0x81, 0x80]
		'truncated AVC SEI unregistered user-data UUID':   [u8(6), 5, 1, 0x81, 0x80]
	}
	for message, bad in bad_sei {
		avc_au_test_reject(avc_au_test_pack([bad, vcl], 4), message)
	}
	mut overflow := []u8{len: 258, init: 255}
	avc_au_test_reject(avc_au_test_pack([avc_au_test_sei(overflow), vcl], 4), 'AVC SEI type or size exceeds the supported limit')
	overflow.prepend(u8(5))
	avc_au_test_reject(avc_au_test_pack([avc_au_test_sei(overflow), vcl], 4), 'AVC SEI type or size exceeds the supported limit')
	big_sei := avc_au_test_sei(avc_au_test_sei_message(5, []u8{len: 33000, init: 1}))
	avc_au_test_reject(avc_au_test_pack([big_sei, big_sei, vcl], 4), 'AVC access unit exceeds the SEI byte budget')
	mut repeated := []u8{}
	for _ in 0 .. max_avc_sei_messages {
		repeated << valid
	}
	small := avc_au_test_sei(valid)
	avc_au_test_reject(avc_au_test_pack([avc_au_test_sei(repeated), small, vcl], 4), 'AVC access unit exceeds the SEI message budget')
	mut nals := [][]u8{len: max_avc_access_unit_nals, init: small}
	nals << vcl
	avc_au_test_reject(avc_au_test_pack(nals, 4), 'AVC access unit exceeds the NAL count limit')
}

fn avc_au_test_load(dir string, name string, count int) !(Track, []Sample) {
	data := os.read_bytes(os.join_path(dir, name + '.mp4'))!
	moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
	assert moofs.len == count
	init := parse_init(data[..moofs[0].start])!
	views := demux_fragment(init, data[moofs[0].start..])!
	assert views.len == count
	return init.tracks[0], views.map(Sample{ ...it, data: it.data.clone() })
}

fn avc_au_test_pixels(frame VideoFrame, pixels []u8, height int) {
	assert frame.width == 640 && frame.height == height
	y := frame.width * height
	cb_end := y + y / 4
	assert frame.y == pixels[..y] && frame.cb == pixels[y..cb_end] && frame.cr == pixels[cb_end..]
}

fn avc_au_test_picture(mut decoder AvcDecoder, sample Sample, visible []u8, coded []u8) ! {
	before := sample.data.clone()
	out := decoder.decode(sample)!
	assert before == sample.data
	assert out.pts == sample.pts && out.timescale == sample.timescale
	avc_au_test_pixels(out, visible, 360)
	reference := decoder.reference or { return error('missing AVC reference after decode') }
	avc_au_test_pixels(reference.frames[0], coded, 368)
}

fn avc_au_test_decode_reject(mut decoder AvcDecoder, sample Sample, message string) {
	before := decoder.reference
	if _ := decoder.decode(sample) {
		assert false, 'accepted invalid access unit or CABAC tail'
	} else {
		assert err.msg() == message
	}
	assert decoder.reference == before
}

fn test_avc_au_native_sei_strict_and_synthetic_aud() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'native_sei', 2)!
	visible := os.read_bytes(os.join_path(dir, 'native_sei.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'native_sei_coded.yuv'))!
	size, full_size := 345600, 353280
	assert visible.len == 2 * size && coded.len == 2 * full_size
	assert samples[0].data[4] == 6 && samples[1].data[4] & 31 == 1
	assert binary.big_endian_u32(samples[0].data) == 559
	mut decoder := new_avc_decoder(track)!
	mut with_aud := new_avc_decoder(track)!
	for i, sample in samples {
		if i == 1 {
			mut bad_timing := avc_au_test_pack([[u8(6), 1, 1, 0xc0, 0x80]], 4)
			bad_timing << sample.data
			avc_au_test_decode_reject(mut decoder, Sample{ ...sample, data: bad_timing },
				'unsupported AVC SEI payload type 1')
		}
		avc_au_test_picture(mut decoder, sample, visible[i * size..(i + 1) * size], coded[i * full_size..(
			i + 1) * full_size])!
		// Add a standards-authored delimiter in a separate control.
		mut prefixed := avc_au_test_pack([
			[u8(9), if i == 0 { u8(0x10) } else { u8(0x30) }],
		], 4)
		prefixed << sample.data
		avc_au_test_picture(mut with_aud, Sample{ ...sample, data: prefixed }, visible[i * size..(
			i + 1) * size], coded[i * full_size..(i + 1) * full_size])!
	}
}

fn test_avc_au_default_x264_strict_and_explicit_tail_mode() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'default_x264', 3)!
	original := samples[0]
	assert original.data[4] == 6 && original.data.last() == 0x61
	mut strict := new_avc_decoder(track)!
	avc_au_test_decode_reject(mut strict, original, 'nonzero codec alignment padding')
	mut compatible := new_avc_decoder_with_options(track, AvcDecoderOptions{
		allow_x264_cabac_padding_bit: true
	})!
	for tail, message in {
		u8(0x62): 'nonzero codec alignment padding'
		u8(0x63): 'nonzero codec alignment padding'
		u8(0x40): 'High AVC CABAC slice end does not match picture geometry'
	} {
		mut changed := original.data.clone()
		changed[changed.len - 1] = tail
		avc_au_test_decode_reject(mut compatible, Sample{ ...original, data: changed },
			message)
	}
	// Keep the native marker, but add a zero word. This falls outside the exception.
	nal := avc_sample_nal(original, 4)!
	mut suffixed := original.data.clone()
	suffixed << [u8(0), 0, 3]
	length_offset := original.data.len - nal.len - 4
	binary.big_endian_put_u32(mut suffixed[length_offset..], u32(nal.len + 3))
	avc_au_test_decode_reject(mut compatible, Sample{ ...original, data: suffixed }, 'nonzero codec alignment padding')

	visible := os.read_bytes(os.join_path(dir, 'default_x264.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'default_x264_coded.yuv'))!
	size, full_size := 345600, 353280
	assert visible.len == 3 * size && coded.len == 3 * full_size
	assert samples[1].pts > samples[2].pts
	// FFmpeg raw output is in display order (I, B, P); packets are I, P, B.
	for i, display in [0, 2] {
		avc_au_test_picture(mut compatible, samples[i], visible[display * size..(display + 1) * size],
			coded[display * full_size..(display + 1) * full_size])!
	}
	avc_au_test_decode_reject(mut compatible, samples[2], 'High AVC CABAC requires a reference P picture')
}
