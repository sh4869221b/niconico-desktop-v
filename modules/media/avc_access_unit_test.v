module media

import crypto.sha256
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
		avc_au_test_reject(avc_au_test_pack([idr, tail], 4), 'AVC access unit allows only filler after its single slice NAL')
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

fn test_avc_au_accepts_only_bounded_filler_after_the_slice() ! {
	idr := [u8(0x65), 0x80]
	filler := [u8(12), 0xff, 0xff, 0x80]
	empty_filler := [u8(12), 0x80]
	for width in [1, 2, 4] {
		sample := Sample{
			data: avc_au_test_pack([idr, filler, empty_filler], width)
		}
		assert avc_sample_nal(sample, width)! == idr
	}
	avc_au_test_reject(avc_au_test_pack([filler, idr], 4), 'AVC filler must follow its slice NAL')
	for invalid in [[u8(0x2c), 0x80], [u8(12), 0x81], [u8(12), 0xfe, 0x80]] {
		avc_au_test_reject(avc_au_test_pack([idr, invalid], 4), 'invalid AVC filler NAL')
	}
	avc_au_test_reject(avc_au_test_pack([idr, filler, idr], 4), 'AVC access unit allows only filler after its single slice NAL')
	mut bounded := [idr]
	for _ in 1 .. max_avc_access_unit_nals {
		bounded << filler
	}
	assert avc_sample_nal(Sample{ data: avc_au_test_pack(bounded, 4) }, 4)! == idr
	bounded << empty_filler
	avc_au_test_reject(avc_au_test_pack(bounded, 4), 'AVC access unit exceeds the NAL count limit')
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

fn avc_au_test_b_picture(mut decoder AvcDecoder, sample Sample, visible []u8, coded []u8) ! {
	anchors := decoder.reference or { return error('missing default x264 anchors') }
	vcl := avc_sample_nal(sample, decoder.length_size)!
	avc_au_test_pixels(avc_cabac_b_picture(vcl, sample, decoder.sps, decoder.pps, anchors,
		decoder.options, false)!.frame, coded, 368)
	original := sample.data.clone()
	frame := decoder.decode(sample)!
	avc_au_test_pixels(frame, visible, 360)
	assert sample.data == original && frame.pts == sample.pts && frame.timescale == sample.timescale
	after := decoder.reference or { return error('missing references after B') }
	assert after == anchors && (decoder.b_between_references || decoder.earlier_b_used)
}

fn avc_au_test_decode_reject(mut decoder AvcDecoder, sample Sample, message string) {
	before := decoder.reference
	b_before := decoder.b_between_references
	earlier_before := decoder.earlier_b_used
	if _ := decoder.decode(sample) {
		assert false, 'accepted invalid access unit or CABAC tail'
	} else {
		assert err.msg() == message
	}
	assert decoder.reference == before && decoder.b_between_references == b_before
		&& decoder.earlier_b_used == earlier_before
}

fn avc_au_test_corpus_prefix(dir string, name string, count int, options AvcDecoderOptions) !(int, string) {
	track, samples := avc_au_test_load(dir, name, count)!
	visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
	coded := os.read_bytes(os.join_path(dir, name + '_coded.yuv'))!
	size, full_size := 345600, 353280
	assert visible.len == count * size && coded.len == count * full_size
	mut decoder := new_avc_decoder_with_options(track, options)!
	for index, sample in samples {
		before := decoder
		input := sample.data.clone()
		frame := decoder.decode(sample) or {
			assert decoder.reference == before.reference
			assert decoder.b_between_references == before.b_between_references
			assert decoder.earlier_b_used == before.earlier_b_used
			assert sample.data == input
			return index, err.msg()
		}
		assert frame.pts == sample.pts && frame.timescale == sample.timescale
		assert sample.data == input
		display := samples.filter(it.pts < sample.pts).len
		avc_au_test_pixels(frame, visible[display * size..(display + 1) * size], 360)
		nal := avc_sample_nal(sample, decoder.length_size)!
		full := if nal[0] & 0x60 == 0 {
			anchors := before.reference or { return error('missing corpus B anchors') }

			avc_cabac_b_picture(nal, sample, decoder.sps, decoder.pps, anchors, options,
				false)!.frame
		} else {
			reference := decoder.reference or { return error('missing coded corpus picture') }
			reference.frames[0]
		}
		avc_au_test_pixels(full, coded[display * full_size..(display + 1) * full_size],
			368)
	}
	return count, ''
}

struct AvcX264CorpusCase {
	name    string
	count   int
	passed  [3]int
	stopped [3]string
}

fn test_avc_au_x264_corpus_final_alignment_compatibility() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	options := [AvcDecoderOptions{}, AvcDecoderOptions{
		allow_x264_cabac_padding_bit: true
	}, AvcDecoderOptions{
		allow_x264_cabac_final_alignment_bit: true
	}]
	alignment := 'nonzero codec alignment padding'
	budget := 'AVC CABAC bin budget exhausted'
	cases := [
		AvcX264CorpusCase{'default_x264_shifted', 8, [0, 4, 8]!, [alignment, alignment, '']!},
		AvcX264CorpusCase{'corpus_testsrc2_default', 12, [2, 2, 12]!, [alignment, alignment, '']!},
		AvcX264CorpusCase{'corpus_testsrc2_bounded', 12, [0, 2, 12]!, [alignment, alignment, '']!},
		AvcX264CorpusCase{'corpus_testsrc_default', 12, [0, 4, 12]!, [alignment, alignment, '']!},
		AvcX264CorpusCase{'corpus_testsrc_bounded', 12, [0, 2, 12]!, [alignment, alignment, '']!},
		AvcX264CorpusCase{'corpus_scroll_default', 12, [0, 2, 12]!, [alignment, alignment, '']!},
		AvcX264CorpusCase{'corpus_scroll_bounded', 12, [0, 2, 12]!, [alignment, alignment, '']!},
		AvcX264CorpusCase{'corpus_automaton_default', 12, [0, 0, 0]!, [budget, budget, budget]!},
		AvcX264CorpusCase{'corpus_automaton_bounded', 12, [0, 0, 0]!, [budget, budget, budget]!},
	]
	for item in cases {
		for dense in [false, true] {
			mut passed, mut failures := item.passed, item.stopped
			if dense && item.name == 'corpus_automaton_default' {
				passed = [0, 5, 12]!
				failures = [alignment, alignment, '']!
			} else if dense && item.name == 'corpus_automaton_bounded' {
				passed = [0, 1, 1]!
				failures = [alignment, budget, budget]!
			}
			for policy, option in options {
				config := AvcDecoderOptions{
					...option
					allow_dense_cabac_idr: dense
				}
				n, stopped := avc_au_test_corpus_prefix(dir, item.name, item.count, config)!
				assert n == passed[policy], '${item.name}, policy ${policy}, dense ${dense}: ${stopped}'
				assert stopped == failures[policy], '${item.name}, policy ${policy}, dense ${dense}'
			}
		}
	}
}

fn test_avc_au_25fps_default_x264_earlier_b() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	name := 'testsrc2_default_25fps'
	strict_count, strict_error := avc_au_test_corpus_prefix(dir, name, 12, AvcDecoderOptions{})!
	assert strict_count == 0 && strict_error == 'nonzero codec alignment padding'
	legacy_count, legacy_error := avc_au_test_corpus_prefix(dir, name, 12, AvcDecoderOptions{
		allow_x264_cabac_padding_bit: true
	})!
	assert legacy_count == 2 && legacy_error == strict_error
	count, issue := avc_au_test_corpus_prefix(dir, name, 12, AvcDecoderOptions{
		allow_x264_cabac_final_alignment_bit: true
	})!
	assert count == 12 && issue == ''
}

fn avc_au_test_720p_prefix(track Track, samples []Sample, timestamps []i64, pixels []u8,
	options AvcDecoderOptions) !(int, string) {
	mut decoder := new_avc_decoder_with_options(track, options)!
	assert decoder.sps.mb_width == avc_720p_mb_width && decoder.sps.mb_height == avc_720p_mb_height
	luma := 1280 * 720
	size := luma * 3 / 2
	for index, sample in samples {
		before := decoder
		input := sample.data.clone()
		frame := decoder.decode(sample) or {
			assert decoder.reference == before.reference
			assert decoder.b_between_references == before.b_between_references
			assert decoder.earlier_b_used == before.earlier_b_used && sample.data == input
			return index, err.msg()
		}
		assert sample.data == input && frame.pts == sample.pts && frame.timescale == track.timescale
		assert frame.width == 1280 && frame.height == 720
		display := timestamps.index(frame.pts)
		assert display >= 0
		picture := pixels[display * size..(display + 1) * size]
		cb_end := luma + luma / 4
		assert frame.y == picture[..luma]
		assert frame.cb == picture[luma..cb_end] && frame.cr == picture[cb_end..]
		nal := avc_sample_nal(sample, decoder.length_size)!
		if nal[0] & 0x60 != 0 {
			ref := decoder.reference or { return error('missing 720p reference') }
			assert ref.count <= 4 && ref.frames[0] == frame
		} else {
			assert decoder.reference == before.reference
		}
	}
	return samples.len, ''
}

fn test_avc_au_native_720p_geometry_and_ffmpeg_oracle() ! {
	dir := os.getenv('NICO_AVC_CABAC_720P_TESTDATA')
	if dir == '' {
		return
	}
	for name, count in {
		'low':    24
		'medium': 24
		'strict': 6
	} {
		track, samples := avc_au_test_load(dir, name, count)!
		pts := os.read_lines(os.join_path(dir, name + '.pts'))!
		packets := os.read_lines(os.join_path(dir, name + '.packets'))!
		pixels := os.read_bytes(os.join_path(dir, name + '.yuv'))!
		assert pts.len == count + 1 && pts[0].u32() == track.timescale
		assert pixels.len == count * 1382400 && packets.len == count
		timestamps := pts[1..].map(it.i64())
		for index, sample in samples {
			packet := packets[index].split(' ')
			assert sample.dts == packet[0].i64() && sample.pts == packet[1].i64()
		}
		for policy in [
			AvcDecoderOptions{},
			AvcDecoderOptions{
				allow_x264_cabac_padding_bit:         true
				allow_x264_cabac_final_alignment_bit: true
				allow_dense_cabac_idr:                true
				allow_dense_cabac_p_bypass:           true
			},
		] {
			if _ := new_avc_decoder_with_options(track, policy) {
				assert false, '720p admitted without geometry opt-in'
			} else {
				assert err.msg() == 'High AVC CABAC picture exceeds the supported macroblock dimensions'
			}
		}
		for policy, expected in [0, 4, 24, 0, 0, 24] {
			n, stopped := avc_au_test_720p_prefix(track, samples, timestamps, pixels,
				AvcDecoderOptions{
				allow_cabac_720p:                     true
				allow_x264_cabac_padding_bit:         policy == 1
				allow_x264_cabac_final_alignment_bit: policy == 2 || policy == 5
				allow_dense_cabac_idr:                policy == 3 || policy == 5
				allow_dense_cabac_p_bypass:           policy == 4 || policy == 5
			})!
			want := if name == 'strict' { count } else { expected }
			assert n == want, '${name} option ${policy}: ${stopped}'
			assert stopped == if n == count {
				''
			} else {
				'nonzero codec alignment padding'
			}
		}
	}
}

fn test_avc_au_720p_limits_and_failed_retry() ! {
	dir := os.getenv('NICO_AVC_CABAC_720P_TESTDATA')
	if dir == '' {
		return
	}
	opts := AvcDecoderOptions{
		allow_cabac_720p: true
	}
	dimension := 'High AVC CABAC picture exceeds the supported macroblock dimensions'
	for name, message in {
		'narrow':    dimension
		'tall':      dimension
		'cropped':   dimension
		'five_refs': 'AVC sequence exceeds the supported short-term reference budget'
	} {
		track, _ := avc_au_test_load(dir, name, 1)!
		if _ := new_avc_decoder_with_options(track, opts) {
			assert false, 'admitted unsupported 720p track: ${name}'
		} else {
			assert err.msg() == message
		}
	}

	track, samples := avc_au_test_load(dir, 'strict', 6)!
	mut low_level := track.config.clone()
	// avcC and its embedded SPS must agree on the declared level.
	assert low_level[3] == 31 && low_level[11] == 31
	low_level[3] = 30
	low_level[11] = 30
	if _ := new_avc_decoder_with_options(Track{ ...track, config: low_level }, opts) {
		assert false, 'admitted 3600 macroblocks with level below 3.1'
	} else {
		assert err.msg() == dimension
	}

	mut decoder := new_avc_decoder_with_options(track, opts)!
	decoder.decode(samples[0])!
	p := samples[1]
	avc_au_test_decode_reject(mut decoder, Sample{ ...p, data: []u8{len: max_avc_sample + 1} },
		'AVC sample exceeds size limit')
	avc_au_test_decode_reject(mut decoder, Sample{ ...p, data: p.data[..p.data.len - 2] },
		'invalid or truncated AVC NAL length')
	retry := decoder.decode(p)!
	assert retry.pts == p.pts && retry.width == 1280 && retry.height == 720
}

fn avc_au_test_1080p_pixels(frame VideoFrame, pixel []u8, height int) {
	assert frame.width == 1920 && frame.height == height
	luma := frame.width * height
	chroma_end := luma + luma / 4
	assert frame.y == pixel[..luma] && frame.cb == pixel[luma..chroma_end]
	assert frame.cr == pixel[chroma_end..]
}

fn avc_au_test_1080p_prefix(track Track, samples []Sample, timestamps []i64, visible []u8,
	coded []u8, options AvcDecoderOptions) !(int, string) {
	mut decoder := new_avc_decoder_with_options(track, options)!
	assert decoder.sps.mb_width == 120 && decoder.sps.mb_height == 68
	assert decoder.sps.crop == AvcCrop{
		bottom: 4
	} && decoder.sps.level == 40
	for index, sample in samples {
		before := decoder
		original := sample.data.clone()
		frame := decoder.decode(sample) or {
			assert decoder.reference == before.reference
			assert decoder.b_between_references == before.b_between_references
			assert decoder.earlier_b_used == before.earlier_b_used && sample.data == original
			return index, err.msg()
		}
		assert frame.pts == sample.pts && frame.timescale == track.timescale
			&& sample.data == original
		display := timestamps.index(frame.pts)
		assert display >= 0
		avc_au_test_1080p_pixels(frame, visible[display * 3110400..(display + 1) * 3110400],
			1080)
		nal := avc_sample_nal(sample, decoder.length_size)!
		full := if nal[0] & 0x60 != 0 {
			ref := decoder.reference or { return error('missing coded 1080p reference') }
			assert ref.count <= 4
			ref.frames[0]
		} else {
			assert decoder.reference == before.reference
			anchors := before.reference or { return error('missing 1080p B references') }

			avc_cabac_b_picture(nal, sample, decoder.sps, decoder.pps, anchors, options,
				before.earlier_b_used)!.frame
		}
		avc_au_test_1080p_pixels(full, coded[display * 3133440..(display + 1) * 3133440],
			1088)
	}
	return samples.len, ''
}

fn test_avc_au_native_1080p_coded_and_cropped_oracle() ! {
	dir := os.getenv('NICO_AVC_CABAC_1080P_TESTDATA')
	if dir == '' {
		return
	}
	for name, counts in {
		'low':    [0, 2, 20]!
		'medium': [2, 4, 20]!
		'strict': [6, 6, 6]!
	} {
		track, samples := avc_au_test_load(dir, name, counts[2])!
		pts := os.read_lines(os.join_path(dir, name + '.pts'))!
		packets := os.read_lines(os.join_path(dir, name + '.packets'))!
		visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
		coded := os.read_bytes(os.join_path(dir, name + '_coded.yuv'))!
		assert pts.len == samples.len + 1 && pts[0].u32() == track.timescale
		assert packets.len == samples.len && visible.len == samples.len * 3110400
		assert coded.len == samples.len * 3133440
		timestamps := pts[1..].map(it.i64())
		for index, sample in samples {
			packet := packets[index].split(' ')
			assert sample.dts == packet[0].i64() && sample.pts == packet[1].i64()
		}
		for policy, count in counts {
			n, issue := avc_au_test_1080p_prefix(track, samples, timestamps, visible,
				coded, AvcDecoderOptions{
				allow_cabac_1080p_probe:              true
				allow_x264_cabac_padding_bit:         policy == 1
				allow_x264_cabac_final_alignment_bit: policy == 2
			})!
			assert n == count, '${name} policy ${policy}: ${issue}'
			assert issue == if n == samples.len {
				''
			} else {
				'nonzero codec alignment padding'
			}
		}
	}
}

fn test_avc_au_1080p_probe_rejects_outside_its_geometry_and_budget() ! {
	dir := os.getenv('NICO_AVC_CABAC_1080P_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'strict', 6)!
	probe := AvcDecoderOptions{
		allow_cabac_1080p_probe: true
	}
	dimensions := 'High AVC CABAC picture exceeds the supported macroblock dimensions'
	for opts in [AvcDecoderOptions{}, AvcDecoderOptions{
		allow_cabac_720p:                     true
		allow_x264_cabac_final_alignment_bit: true
	}] {
		if _ := new_avc_decoder_with_options(track, opts) {
			assert false, '1080p admitted without the probe'
		} else {
			assert err.msg() == dimensions
		}
	}
	for fixture, message in {
		'uncropped': dimensions
		'narrow':    dimensions
		'top_crop':  dimensions
		'five_refs': 'AVC sequence exceeds the supported short-term reference budget'
	} {
		other, _ := avc_au_test_load(dir, fixture, 1)!
		if _ := new_avc_decoder_with_options(other, probe) {
			assert false, '1080p probe admitted ${fixture}'
		} else {
			assert err.msg() == message
		}
	}
	for level in [u8(32), 41] {
		mut config := track.config.clone()
		assert config[3] == 40 && config[11] == 40
		config[3] = level
		config[11] = level
		if _ := new_avc_decoder_with_options(Track{ ...track, config: config }, probe) {
			assert false, '1080p probe admitted another level'
		} else {
			assert err.msg() == dimensions
		}
	}
	for enabled in [false, true] {
		if _ := new_avc_decoder_with_options(track, AvcDecoderOptions{
			...probe
			allow_dense_cabac_idr:      enabled
			allow_dense_cabac_p_bypass: !enabled
		})
		{
			assert false, '1080p probe admitted an expanded CABAC bin budget'
		} else {
			assert err.msg() == 'High AVC 1080p probe requires the regular CABAC bin budget'
		}
	}
	assert avc_cabac_single_slice_budget(max_avc_sample, 120 * 68)! == avc_cabac_max_bins
	multi_track, multi_samples := avc_au_test_load(dir, 'multi_slice', 1)!
	mut multi := new_avc_decoder_with_options(multi_track, probe)!
	avc_au_test_decode_reject(mut multi, multi_samples[0], 'AVC access unit allows only filler after its single slice NAL')

	mut decoder := new_avc_decoder_with_options(track, probe)!
	decoder.decode(samples[0])!
	p := samples[1]
	avc_au_test_decode_reject(mut decoder, Sample{ ...p, data: []u8{len: max_avc_sample + 1} },
		'AVC sample exceeds size limit')
	avc_au_test_decode_reject(mut decoder, Sample{ ...p, data: p.data[..p.data.len - 2] },
		'invalid or truncated AVC NAL length')
	retry := decoder.decode(p)!
	assert retry.pts == p.pts && retry.height == 1080
	ref := decoder.reference or { return error('missing 1080p reference after retry') }
	assert ref.frames[0].height == 1088
}

fn test_avc_au_native_filler_preserves_the_strict_cabac_result() ! {
	dir := os.getenv('NICO_AVC_STRICT_INTEROP_TESTDATA')
	if dir == '' {
		return
	}
	name := 'strict_filler'
	count, reason := avc_au_test_corpus_prefix(dir, name, 9, AvcDecoderOptions{})!
	assert count == 2 && reason == 'nonzero codec alignment padding'
	for opts in [
		AvcDecoderOptions{
			allow_x264_cabac_padding_bit: true
		},
		AvcDecoderOptions{
			allow_x264_cabac_final_alignment_bit: true
		},
	] {
		n, stopped := avc_au_test_corpus_prefix(dir, name, 9, opts)!
		assert n == 9, stopped
	}
}

fn test_avc_au_first_idr_transport_and_stop_boundary_are_independent() ! {
	dir := os.getenv('NICO_AVC_STRICT_INTEROP_TESTDATA')
	if dir == '' {
		return
	}
	for label, name in {
		'360_scroll': 'corpus_scroll_default'
		'720_low':    'low'
		'720_medium': 'medium'
	} {
		hd := label.starts_with('720')
		source := if hd {
			os.getenv('NICO_AVC_CABAC_720P_TESTDATA')
		} else {
			os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
		}
		track, samples := avc_au_test_load(source, name, if hd { 24 } else { 12 })!
		lines := os.read_lines(os.join_path(dir, label + '.txt'))!
		assert lines.len == 7
		sample := samples[0]
		nal := avc_sample_nal(sample, 4)!
		assert sha256.sum(sample.data).hex() == lines[0]
		assert sha256.sum(nal).hex() == lines[1]
		offset := lines[2].int()
		assert nal == sample.data[offset..offset + lines[3].int()]
		assert offset + nal.len == sample.data.len
		rbsp := avc_cabac_vcl_reader(nal)!
		assert rbsp.data.len == lines[4].int()
		stop, width := lines[5].int(), lines[6].int()
		assert stop + width + 1 == rbsp.data.len * 8
		assert nal.last() & u8(1 << width) != 0 && nal.last() & u8((1 << width) - 1) == 1

		pixels := os.read_bytes(os.join_path(source, name + '.yuv'))!
		coded := if hd { pixels } else { os.read_bytes(os.join_path(source, name + '_coded.yuv'))! }
		visible_samples := if hd { 1382400 } else { 345600 }
		coded_samples := if hd { 1382400 } else { 353280 }
		luma := visible_samples * 2 / 3
		chroma_end := luma + luma / 4

		mut aligned := nal.clone()
		aligned[aligned.len - 1] &= 0xfe
		mut extra_word := aligned.clone()
		extra_word << [u8(0), 0, 3]
		mut missing_stop := nal.clone()
		missing_stop[missing_stop.len - 1] ^= u8(1 << width)
		mut other_alignment := nal.clone()
		other_alignment[other_alignment.len - 1] |= 2
		mut garbage := aligned.clone()
		garbage << u8(0x80)
		mut misplaced_marker := nal.clone()
		misplaced_marker << [u8(0), 0, 3]
		mut overclaim := avc_au_test_pack([nal], 4)
		binary.big_endian_put_u32(mut overclaim, u32(nal.len + 1))
		for policy in 0 .. 3 {
			mut decoder := new_avc_decoder_with_options(track, AvcDecoderOptions{
				allow_cabac_720p:                     hd
				allow_x264_cabac_padding_bit:         policy == 1
				allow_x264_cabac_final_alignment_bit: policy == 2
			})!
			variants := if policy == 0 {
				avc_au_test_decode_reject(mut decoder, sample, 'nonzero codec alignment padding')
				[aligned, extra_word]
			} else {
				[nal, aligned, extra_word]
			}
			for accepted in variants {
				frame := decoder.decode(Sample{
					...sample
					data: avc_au_test_pack([
						accepted,
					], 4)
				})!
				assert frame.pts == sample.pts && frame.timescale == sample.timescale
				assert frame.width == if hd {
					1280
				} else {
					640
				}
				assert frame.height == if hd {
					720
				} else {
					360
				}
				assert frame.y == pixels[..luma] && frame.cb == pixels[luma..chroma_end]
				assert frame.cr == pixels[chroma_end..visible_samples]
				ref := decoder.reference or { return error('missing verified IDR reference') }
				stored := ref.frames[0]
				assert stored.y.len + stored.cb.len + stored.cr.len == coded_samples
				if !hd {
					avc_au_test_pixels(stored, coded[..coded_samples], 368)
				} else {
					assert stored == frame
				}
			}
			for malformed in [
				AvcInteropInvalid{missing_stop, if hd {
					'invalid AVC CABAC terminating bit'
				} else {
					'High AVC CABAC slice end does not match picture geometry'
				}},
				AvcInteropInvalid{other_alignment, 'nonzero codec alignment padding'},
				AvcInteropInvalid{garbage, 'invalid AVC CABAC trailing zero words'},
				AvcInteropInvalid{misplaced_marker, 'nonzero codec alignment padding'},
			] {
				avc_au_test_decode_reject(mut decoder, Sample{
					...sample
					data: avc_au_test_pack([
						malformed.nal,
					], 4)
				}, malformed.reason)
			}
			avc_au_test_decode_reject(mut decoder, Sample{ ...sample, data: overclaim },
				'invalid or truncated AVC NAL length')
		}
	}
}

struct AvcInteropInvalid {
	nal    []u8
	reason string
}

fn test_avc_au_dense_idr_bin_budget_and_strict_zero_words() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	for name in ['corpus_automaton_default', 'corpus_automaton_bounded', 'dense_idr_over_limit'] {
		over_limit := name == 'dense_idr_over_limit'
		track, samples := avc_au_test_load(dir, name, if over_limit { 1 } else { 12 })!
		native := samples[0]
		nal := avc_sample_nal(native, 4)!
		padded := os.read_bytes(os.join_path(dir, name + '_zero_words.nal'))!
		assert padded.len > nal.len && padded[..nal.len - 1] == nal[..nal.len - 1]
		assert padded[nal.len - 1] == nal.last() & 0xfe
		corrected := Sample{
			...native
			data: avc_au_test_pack([padded], 4)
		}
		visible := os.read_bytes(os.join_path(dir, name + '.yuv'))![..345600]
		coded := os.read_bytes(os.join_path(dir, name + '_coded.yuv'))![..353280]

		mut strict := new_avc_decoder(track)!
		// The separately authored conforming variant primes a real window.
		avc_au_test_picture(mut strict, corrected, visible, coded)!
		avc_au_test_decode_reject(mut strict, Sample{
			...native
			data: avc_au_test_pack([padded[..padded.len - 3]], 4)
		}, 'AVC CABAC bin budget exhausted')
		avc_au_test_decode_reject(mut strict, native, 'AVC CABAC bin budget exhausted')

		mut dense := AvcDecoder{
			...strict
			options: AvcDecoderOptions{
				allow_dense_cabac_idr:                true
				allow_x264_cabac_final_alignment_bit: true
			}
		}
		if over_limit {
			// Native QP14 input stays beyond the new work limit, even with both options.
			avc_au_test_decode_reject(mut dense, native, 'AVC CABAC bin budget exhausted')
			avc_au_test_picture(mut dense, corrected, visible, coded)!
		} else {
			mut extra := nal.clone()
			extra << u8(0x80)
			avc_au_test_decode_reject(mut dense, Sample{
				...native
				data: avc_au_test_pack([extra], 4)
			}, 'nonzero codec alignment padding')
			avc_au_test_picture(mut dense, native, visible, coded)!
		}
	}
}

fn test_avc_au_dense_p_bypass_is_distinct_from_normative_padding() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	name := 'corpus_automaton_bounded'
	track, samples := avc_au_test_load(dir, name, 12)!
	visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
	coded := os.read_bytes(os.join_path(dir, name + '_coded.yuv'))!
	size, full_size := 345600, 353280
	idr := os.read_bytes(os.join_path(dir, name + '_zero_words.nal'))!
	anchor := Sample{
		...samples[0]
		data: avc_au_test_pack([idr], 4)
	}
	p := samples[1]
	native := avc_sample_nal(p, 4)!
	padded := os.read_bytes(os.join_path(dir, 'dense_p_zero_words.nal'))!
	assert native.len == 34122 && padded.len == 48999 && padded[..native.len] == native
	assert avc_cabac_single_slice_budget(native.len, 920)! == 452288
	assert avc_cabac_single_slice_budget(padded.len - 3, 920)! == 610944
	assert avc_cabac_single_slice_budget(padded.len, 920)! == 610976
	display := samples.filter(it.pts < p.pts).len
	show := visible[display * size..(display + 1) * size]
	full := coded[display * full_size..(display + 1) * full_size]

	// A strictly padded IDR isolates the P budget and tail from the IDR policy.
	mut p_on_idr := new_avc_decoder_with_options(track, AvcDecoderOptions{
		allow_dense_cabac_p_bypass:           true
		allow_x264_cabac_final_alignment_bit: true
	})!
	avc_au_test_decode_reject(mut p_on_idr, samples[0], 'AVC CABAC bin budget exhausted')
	mut strict := new_avc_decoder(track)!
	avc_au_test_picture(mut strict, anchor, visible[..size], coded[..full_size])!
	mut only_p := AvcDecoder{
		...strict
		options: AvcDecoderOptions{
			allow_dense_cabac_p_bypass: true
		}
	}
	mut existing := AvcDecoder{
		...strict
		options: AvcDecoderOptions{
			allow_dense_cabac_idr:                true
			allow_x264_cabac_final_alignment_bit: true
		}
	}
	avc_au_test_decode_reject(mut existing, p, 'AVC CABAC bin budget exhausted')
	avc_au_test_decode_reject(mut strict, p, 'AVC CABAC bin budget exhausted')
	avc_au_test_decode_reject(mut strict, Sample{
		...p
		data: avc_au_test_pack([
			padded[..padded.len - 3],
		], 4)
	}, 'AVC CABAC bin budget exhausted')
	corrected := Sample{
		...p
		data: avc_au_test_pack([padded], 4)
	}
	avc_au_test_picture(mut strict, corrected, show, full)!

	mut bad_stop := native[..native.len - 1].clone()
	bad_stop << padded[native.len..]
	mut bad_align := padded.clone()
	bad_align[native.len - 1] = 0x81
	mut bad_word := padded.clone()
	bad_word << u8(1)
	for bad in [
		AvcDensePInvalid{bad_stop, 'invalid AVC CABAC terminating bit'},
		AvcDensePInvalid{bad_align, 'nonzero codec alignment padding'},
		AvcDensePInvalid{bad_word, 'invalid AVC CABAC trailing zero words'},
	] {
		avc_au_test_decode_reject(mut only_p, Sample{
			...p
			data: avc_au_test_pack([
				bad.nal,
			], 4)
		}, bad.message)
	}
	// The x264 low-bit exception still requires that no zero words follow.
	mut with_alignment := AvcDecoder{
		...only_p
		options: AvcDecoderOptions{
			allow_dense_cabac_p_bypass:           true
			allow_x264_cabac_final_alignment_bit: true
		}
	}
	avc_au_test_decode_reject(mut with_alignment, Sample{
		...p
		data: avc_au_test_pack([
			bad_align,
		], 4)
	}, 'nonzero codec alignment padding')
	avc_au_test_picture(mut only_p, p, show, full)!
	assert only_p.reference == strict.reference
	avc_au_test_decode_reject(mut only_p, samples[2], 'nonzero codec alignment padding')

	// All native reference and dependent pictures remain byte-for-byte intact.
	count, issue := avc_au_test_corpus_prefix(dir, name, 12, AvcDecoderOptions{
		allow_dense_cabac_idr:                true
		allow_dense_cabac_p_bypass:           true
		allow_x264_cabac_final_alignment_bit: true
	})!
	assert count == 12 && issue == ''
}

struct AvcDensePInvalid {
	nal     []u8
	message string
}

fn test_avc_au_final_alignment_rejects_corruption_without_committing_reference_b() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'default_x264_shifted', 8)!
	mut decoder := new_avc_decoder_with_options(track, AvcDecoderOptions{
		allow_x264_cabac_final_alignment_bit: true
	})!
	for sample in samples[..4] {
		decoder.decode(sample)!
	}
	original := samples[4]
	nal := avc_sample_nal(original, 4)!
	// Reference B POC 6. Independent FFmpeg CABAC trace finds stop plus
	// alignment 1001, so both the stop and the middle bits are testable.
	assert nal[0] == 0x41 && nal.last() == 0x99
	for tail, message in {
		u8(0x91): 'High AVC CABAC slice end does not match picture geometry' // Stop cleared.
		u8(0x9b): 'nonzero codec alignment padding' // Another alignment bit set.
	} {
		mut corrupt := nal.clone()
		corrupt[corrupt.len - 1] = tail
		avc_au_test_decode_reject(mut decoder, Sample{
			...original
			data: avc_au_test_pack([
				corrupt,
			], 4)
		}, message)
	}
	mut suffixed := nal.clone()
	suffixed << [u8(0), 0, 3] // An escaped trailing zero word.
	avc_au_test_decode_reject(mut decoder, Sample{
		...original
		data: avc_au_test_pack([
			suffixed,
		], 4)
	}, 'nonzero codec alignment padding')
	avc_au_test_decode_reject(mut decoder, Sample{
		...original
		data: avc_au_test_pack([
			nal[..nal.len - 1],
		], 4)
	}, 'truncated or invalid codec bit field')

	visible := os.read_bytes(os.join_path(dir, 'default_x264_shifted.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'default_x264_shifted_coded.yuv'))!
	avc_au_test_picture(mut decoder, original, visible[3 * 345600..4 * 345600], coded[3 * 353280..4 * 353280])!
	refs := decoder.reference or { return error('missing original reference B after retry') }
	assert refs.count == 3 && refs.pocs[0].top == 6 && refs.frame_nums[..3] == [u32(3), 2, 1]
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
	anchors := compatible.reference or { return error('missing default x264 anchors') }
	b := samples[2]
	vcl := avc_sample_nal(b, 4)!
	assert vcl[0] == 0x01 && vcl.last() == 0xc1
	mut b_header := avc_cabac_vcl_reader(vcl)!
	assert avc_cabac_b_header(mut b_header, compatible.sps, compatible.pps, anchors, false)!.spatial_direct
	assert compatible.sps.direct_8x8 && compatible.pps.weighted_bipred == 2
	mut strict_b := AvcDecoder{
		...compatible
		options: AvcDecoderOptions{}
	}
	avc_au_test_decode_reject(mut strict_b, b, 'nonzero codec alignment padding')

	for tail, message in {
		u8(0xc2): 'nonzero codec alignment padding'
		u8(0xc3): 'nonzero codec alignment padding'
		u8(0x81): 'invalid AVC CABAC terminating bit'
	} {
		mut changed := vcl.clone()
		changed[changed.len - 1] = tail
		avc_au_test_decode_reject(mut compatible, Sample{
			...b
			data: avc_au_test_pack([
				changed,
			], 4)
		}, message)
	}
	// An escaped zero word must not extend the exception past the last RBSP byte.
	mut extra_word := vcl.clone()
	extra_word << [u8(0), 0, 3]
	avc_au_test_decode_reject(mut compatible, Sample{
		...b
		data: avc_au_test_pack([
			extra_word,
		], 4)
	}, 'nonzero codec alignment padding')
	avc_au_test_decode_reject(mut compatible, Sample{
		...b
		data: avc_au_test_pack([
			vcl[..vcl.len - 1],
		], 4)
	}, 'truncated or invalid codec bit field')

	avc_au_test_b_picture(mut compatible, b, visible[size..2 * size], coded[full_size..2 * full_size])!
}

fn test_avc_au_default_x264_four_pictures_decodes_reference_b() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'default_x264_four', 4)!
	visible := os.read_bytes(os.join_path(dir, 'default_x264_four.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'default_x264_four_coded.yuv'))!
	size, full_size := 345600, 353280
	assert visible.len == 4 * size && coded.len == 4 * full_size
	// In the four-picture encode, the future anchor is at display index 3.
	mut decoder := new_avc_decoder_with_options(track, AvcDecoderOptions{
		allow_x264_cabac_padding_bit: true
	})!
	for i, display in [0, 3] {
		avc_au_test_picture(mut decoder, samples[i], visible[display * size..(display + 1) * size],
			coded[display * full_size..(display + 1) * full_size])!
	}
	nal := avc_sample_nal(samples[2], 4)!
	assert nal[0] == 0x41 // nal_ref_idc=2, coded slice of a non-IDR picture.
	mut header := avc_cabac_vcl_reader(nal)!
	first_mb := header.ue()!
	slice_type := header.ue()!
	assert first_mb == 0 && slice_type == 6 // B slice.
	mut strict_b := AvcDecoder{
		...decoder
		options: AvcDecoderOptions{}
	}
	avc_au_test_decode_reject(mut strict_b, samples[2], 'nonzero codec alignment padding')
	avc_au_test_picture(mut decoder, samples[2], visible[size..2 * size], coded[full_size..2 * full_size])!
	strict_b = AvcDecoder{
		...decoder
		options: AvcDecoderOptions{}
	}
	avc_au_test_b_picture(mut strict_b, samples[3], visible[2 * size..3 * size], coded[2 * full_size..3 * full_size])!
}

fn test_avc_au_strict_b_uses_two_l0_slots_and_per_pair_weights() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'b_two_l0', 4)!
	visible := os.read_bytes(os.join_path(dir, 'b_two_l0.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'b_two_l0_coded.yuv'))!
	size, full_size := 345600, 353280
	assert visible.len == 4 * size && coded.len == 4 * full_size
	mut decoder := new_avc_decoder(track)!
	for i, display in [0, 3, 1] {
		avc_au_test_picture(mut decoder, samples[i], visible[display * size..(display + 1) * size],
			coded[display * full_size..(display + 1) * full_size])!
	}
	anchors := decoder.reference or {
		return error('missing anchors before B with two L0 references')
	}

	assert anchors.count == 3 && anchors.pocs[0].top == 2 && anchors.pocs[1].top == 6
	b := samples[3]
	nal := avc_sample_nal(b, 4)!
	mut header := avc_cabac_vcl_reader(nal)!
	slice := avc_cabac_b_header(mut header, decoder.sps, decoder.pps, anchors, false)!
	assert slice.l0_slots[..2] == [0, 2] && slice.l1_slots[0] == 1 && slice.active_l0 == 2
	trace := avc_b_test_native_syntax(decoder, anchors, nal, 20, 4, [65, 27, 29, 769, 29, 0, 0,
		0, 1]!)!
	mut selected := [3]int{}
	for mb in trace {
		for index in 0 .. mb.partitions.count {
			prediction := mb.predictions[index]
			if prediction.mode.uses(0) && prediction.ref_indices[0] == 1 {
				geometry := mb.partitions.parts[index].geometry
				direct := mb.mode in [u8(AvcCabacBMode.skip), u8(AvcCabacBMode.direct)]
				kind := if direct { 2 } else { int(prediction.mode == .bi) }
				selected[kind] += geometry.width * geometry.height / 64
			}
		}
	}
	assert selected == [80, 56, 4]!

	// Remove the older past picture. Normative default L0[1] would
	// overlap L1[0], so this implementation rejects the list at the header.
	mut overlap := AvcDecoder{
		...decoder
		reference: AvcReference{
			...anchors
			count: 2
		}
	}
	avc_au_test_decode_reject(mut overlap, b, 'High AVC B with two L0 references requires two past pictures and one future picture')

	duplicate := os.read_bytes(os.join_path(dir, 'b_two_l0_duplicate.nal'))!
	avc_au_test_decode_reject(mut decoder, Sample{
		...b
		data: avc_au_test_pack([
			duplicate,
		], 4)
	}, 'AVC B reference list modifications are unsupported')
	want := visible[2 * size..3 * size]
	assert avc_b_test_plane_changes(want, os.read_bytes(os.join_path(dir, 'b_two_l0_duplicate.yuv'))!) == [
		4920,
		1539,
		1471,
	]

	mut plain := AvcDecoder{
		...decoder
		pps: Pps{
			...decoder.pps
			weighted_bipred: 0
		}
	}
	plain_visible := os.read_bytes(os.join_path(dir, 'b_two_l0_unweighted.yuv'))!
	plain_coded := os.read_bytes(os.join_path(dir, 'b_two_l0_unweighted_coded.yuv'))!
	avc_au_test_b_picture(mut plain, b, plain_visible, plain_coded)!
	assert avc_b_test_plane_changes(want, plain_visible) == [2567, 672, 631]
	avc_au_test_b_picture(mut decoder, b, want, coded[2 * full_size..3 * full_size])!
}

fn test_avc_b_direct_keeps_nonzero_l0_index_vector_when_colzero_applies() {
	for idx in [u8(1), 2] {
		mut motion := avc_b_motion_grids(2, 2)
		left := avc_p_partition(2, 2, 0, 0)
		avc_b_store_motion(.bi, left, [AvcMotion{4, -8}, AvcMotion{8, 12}]!, [idx, u8(0)]!, mut
			motion)
		pred := avc_b_spatial_prediction(avc_p_partition(3, 2, 0, 0), motion)
		assert pred.mode == .bi && pred.ref_indices[0] == idx
		assert pred.region_vectors(1, 0) == [AvcMotion{4, -8},
			AvcMotion{}]!
		assert pred.region_vectors(1, 1) == [AvcMotion{4, -8},
			AvcMotion{8, 12}]!
		// Equal vectors on two distinct L0 pictures still need bS=1.
		ref0 := AvcMotionCell{
			ready: true
		}
		other := AvcMotionCell{
			ready:   true
			ref_idx: idx
		}
		assert avc_b_filter_motion_changed(ref0, other)
		assert !avc_b_filter_motion_changed(other, other)
	}
	mut motion := avc_b_motion_grids(2, 2)
	left := avc_p_partition(2, 2, 0, 0)
	avc_b_store_motion(.bi, left, [AvcMotion{4, -8}, AvcMotion{8, 12}]!, [u8(0), 1]!, mut
		motion)
	prediction := avc_b_spatial_prediction(avc_p_partition(3, 2, 0, 0), motion)
	assert prediction.mode == .bi && prediction.ref_indices == [u8(0), 1]!
	assert prediction.region_vectors(1, 0) == [AvcMotion{}, AvcMotion{8, 12}]!
}

fn test_avc_au_strict_native_reference_b_and_dependent_b() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'reference_b', 4)!
	visible := os.read_bytes(os.join_path(dir, 'reference_b.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'reference_b_coded.yuv'))!
	size, full_size := 345600, 353280
	assert visible.len == 4 * size && coded.len == 4 * full_size
	mut decoder := new_avc_decoder(track)!
	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	avc_au_test_picture(mut decoder, samples[1], visible[3 * size..], coded[3 * full_size..])!
	before := decoder.reference or { return error('missing reference B anchors') }
	assert before.count == 2 && before.next_frame == 2
	assert before.pocs[0].top == 6 && before.pocs[1].top == 0
	b := samples[2]
	vcl := avc_sample_nal(b, 4)!
	assert vcl[0] == 0x41 && avc_single_b_slice(vcl)
	mut header := avc_cabac_vcl_reader(vcl)!
	slice := avc_cabac_b_header(mut header, decoder.sps, decoder.pps, before, true)!
	assert slice.poc.top == 2 && slice.spatial_direct && slice.l0_slots[0] == 1
		&& slice.l1_slots[0] == 0

	avc_au_test_decode_reject(mut decoder, Sample{ ...b, sync: true }, 'AVC reference B is not a sync picture')
	avc_au_test_decode_reject(mut decoder, Sample{
		...b
		data: avc_au_test_pack([
			[u8(9), 0x30],
			vcl,
		], 4)
	}, 'AVC access unit delimiter excludes the picture type')
	truncated := avc_au_test_pack([vcl[..vcl.len - 1]], 4)
	avc_au_test_decode_reject(mut decoder, Sample{ ...b, data: truncated }, 'truncated or invalid codec bit field')

	avc_au_test_picture(mut decoder, b, visible[size..2 * size], coded[full_size..2 * full_size])!
	stored := decoder.reference or { return error('missing committed reference B') }
	assert stored.latest_b && stored.count == 3 && stored.next_frame == 3
	assert stored.pocs[0].top == 2 && stored.pocs[1] == before.pocs[0]
		&& stored.pocs[2] == before.pocs[1]
	assert stored.frames[1] == before.frames[0] && stored.frames[2] == before.frames[1]
	assert stored.col_zero[0].len == 920 && stored.col_zero[1] == before.col_zero[0]

	dependent := samples[3]
	dependent_vcl := avc_sample_nal(dependent, 4)!
	assert dependent_vcl[0] == 0x01
	mut dependent_header := avc_cabac_vcl_reader(dependent_vcl)!
	leaf := avc_cabac_b_header(mut dependent_header, decoder.sps, decoder.pps, stored,
		false)!
	assert leaf.poc.top == 4 && leaf.l0_slots[0] == 0 && leaf.l1_slots[0] == 1
	// Flip the POC LSB from 4 to 1, before the retained reference B at POC 2.
	mut early := dependent_vcl.clone()
	early[2] ^= 0x02
	early[3] ^= 0x80
	avc_au_test_decode_reject(mut decoder, Sample{
		...dependent
		data: avc_au_test_pack([
			early,
		], 4)
	}, 'High AVC earlier B requires one past and two future references with spatial direct and reorder depth two')
	want := visible[2 * size..3 * size]
	avc_au_test_b_picture(mut decoder, dependent, want, coded[2 * full_size..3 * full_size])!

	// Match the independent FFmpeg control with IDR pixels in the L0 slot.
	// The fixture uses unweighted biprediction and the same L1/colocated data.
	mut replaced := stored
	replaced.frames[0] = stored.frames[2]
	mut control := AvcDecoder{
		...decoder
		reference:            replaced
		b_between_references: false
	}
	wrong := control.decode(dependent)!
	mut wrong_pixels := wrong.y.clone()
	wrong_pixels << wrong.cb
	wrong_pixels << wrong.cr
	assert avc_b_test_plane_changes(want, wrong_pixels) == [16656, 5029, 5013]

	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	reset := decoder.reference or { return error('missing DPB after IDR reset') }
	assert !reset.latest_b && !decoder.b_between_references && reset.count == 1
		&& reset.next_frame == 1
	assert reset.col_zero[0].len == 0 && reset.col_zero[1].len == 0
}

fn test_avc_au_b_mmco1_pair_is_atomic_and_preserves_current_prediction() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'b_mmco1_pair', 7)!
	visible := os.read_bytes(os.join_path(dir, 'b_mmco1_pair.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'b_mmco1_pair_coded.yuv'))!
	size, full_size := 345600, 353280
	assert visible.len == 7 * size && coded.len == 7 * full_size

	mut decoder := new_avc_decoder(track)!
	for index, display in [0, 3, 1, 2, 6] {
		show := visible[display * size..(display + 1) * size]
		full := coded[display * full_size..(display + 1) * full_size]
		if index == 3 {
			avc_au_test_b_picture(mut decoder, samples[index], show, full)!
		} else {
			avc_au_test_picture(mut decoder, samples[index], show, full)!
		}
	}
	before := decoder.reference or { return error('missing pre-marking reference window') }
	assert before.count == 4 && before.next_frame == 4
	assert before.frame_nums == [u32(3), 2, 1, 0]!
	b := samples[5]
	nal := avc_sample_nal(b, 4)!
	mut header := avc_cabac_vcl_reader(nal)!
	slice := avc_cabac_b_header(mut header, decoder.sps, decoder.pps, before, true)!
	assert slice.poc.top == 8 && slice.marking.remove_slots == [3, 1]!
	assert slice.l0_slots[..2] == [2, 1] && slice.l1_slots[0] == 0

	for name, reason in {
		'duplicate': 'AVC reference B MMCO 1 repeats a short-term target'
		'missing':   'AVC reference B MMCO 1 targets an unavailable short-term picture'
		'third':     'AVC reference B supports at most two MMCO 1 commands before termination'
		'other_op':  'AVC reference B marking operation is unsupported'
	} {
		bad := os.read_bytes(os.join_path(dir, 'b_mmco1_pair_' + name + '.nal'))!
		avc_au_test_decode_reject(mut decoder, Sample{
			...b
			data: avc_au_test_pack([
				bad,
			], 4)
		}, reason)
	}
	avc_au_test_decode_reject(mut decoder, Sample{
		...b
		data: avc_au_test_pack([
			nal[..4],
		], 4)
	}, 'truncated or invalid codec bit field')
	mut bad_tail := nal.clone()
	bad_tail << u8(0x80)
	avc_au_test_decode_reject(mut decoder, Sample{
		...b
		data: avc_au_test_pack([
			bad_tail,
		], 4)
	}, 'invalid AVC CABAC trailing zero words')

	// The four-picture exception is only for three past and one future picture.
	mut other_geometry := before
	other_geometry.pocs[3] = AvcPoc0{16, 0, 16, 16}
	mut other := AvcDecoder{
		...decoder
		reference: other_geometry
	}
	avc_au_test_decode_reject(mut other, b, 'High AVC B with two L0 references requires two past pictures and one future picture')

	current := visible[4 * size..5 * size]
	full_current := coded[4 * full_size..5 * full_size]
	next := visible[5 * size..6 * size]
	full_next := coded[5 * full_size..6 * full_size]
	mut alternate := decoder
	avc_au_test_picture(mut decoder, b, current, full_current)!
	after := decoder.reference or { return error('missing native post-marking references') }
	assert after.count == 3 && after.next_frame == 5 && after.b_group_end == 12
	assert after.frame_nums[..3] == [u32(4), 3, 1]
	assert after.frames[1] == before.frames[0] && after.frames[2] == before.frames[2]
	assert after.col_zero[1] == before.col_zero[0] && after.col_zero[2] == before.col_zero[2]
	avc_au_test_b_picture(mut decoder, samples[6], next, full_next)!

	// Now remove both pictures used by current L0, leaving the older IDR.
	// The current B has identical entropy/reconstruction, while its dependent B changes.
	alt := os.read_bytes(os.join_path(dir, 'b_mmco1_pair_alternate.nal'))!
	mut alt_header := avc_cabac_vcl_reader(alt)!
	alt_slice := avc_cabac_b_header(mut alt_header, alternate.sps, alternate.pps, before,
		true)!
	assert alt_slice.marking.remove_slots == [2, 1]!
	assert alt_header.data[(alt_header.pos + 7) / 8..] == header.data[(header.pos + 7) / 8..]
	avc_au_test_picture(mut alternate, Sample{ ...b, data: avc_au_test_pack([alt], 4) },
		current, full_current)!
	alternate_refs := alternate.reference or { return error('missing alternate references') }
	assert alternate_refs.count == 3 && alternate_refs.frame_nums[..3] == [u32(4), 3, 0]
	assert alternate_refs.frames[1] == before.frames[0]
		&& alternate_refs.frames[2] == before.frames[3]
	alt_visible := os.read_bytes(os.join_path(dir, 'b_mmco1_pair_alternate.yuv'))!
	alt_coded := os.read_bytes(os.join_path(dir, 'b_mmco1_pair_alternate_coded.yuv'))!
	avc_au_test_b_picture(mut alternate, samples[6], alt_visible, alt_coded)!
	for pair in [[next, alt_visible], [full_next, alt_coded]] {
		mut differences := 0
		for index, value in pair[0] {
			differences += int(value != pair[1][index])
		}
		assert differences == 9412
	}
}

fn test_avc_au_strict_reference_b_uses_three_l0_entries() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'b_three_l0', 7)!
	visible := os.read_bytes(os.join_path(dir, 'b_three_l0.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'b_three_l0_coded.yuv'))!
	size, full_size := 345600, 353280
	assert visible.len == 7 * size && coded.len == 7 * full_size
	mut decoder := new_avc_decoder(track)!
	for index, display in [0, 3, 1, 2, 6] {
		show := visible[display * size..(display + 1) * size]
		full := coded[display * full_size..(display + 1) * full_size]
		if index == 3 {
			avc_au_test_b_picture(mut decoder, samples[index], show, full)!
		} else {
			avc_au_test_picture(mut decoder, samples[index], show, full)!
		}
	}

	before := decoder.reference or { return error('missing three L0 anchors') }
	assert before.count == 4 && before.frame_nums == [u32(3), 2, 1, 0]!
	b := samples[5]
	nal := avc_sample_nal(b, 4)!
	mut header := avc_cabac_vcl_reader(nal)!
	slice := avc_cabac_b_header(mut header, decoder.sps, decoder.pps, before, true)!
	assert slice.poc.top == 8 && slice.active_l0 == 3 && slice.spatial_direct
	assert slice.l0_slots == [2, 1, 3]! && slice.l1_slots[0] == 0
	assert slice.marking.remove_slots == [3, 1]!
	assert before.pocs[slice.l1_slots[0]].top == 12
	for index, poc in [6, 2, 0] {
		assert before.pocs[slice.l0_slots[index]].top == poc
		weights := [AvcBWeights{43, 21}, AvcBWeights{26, 38},
			AvcBWeights{22, 42}]!
		assert avc_b_implicit_weights(poc, 8, 12)! == weights[index]
	}
	trace := avc_b_test_native_syntax(decoder, before, nal, 19, 8, [80, 43, 36, 747, 12, 0, 0,
		0, 2]!)!
	mut third := [2]int{}
	mut used := [3]bool{}
	for mb in trace {
		for index in 0 .. mb.partitions.count {
			prediction := mb.predictions[index]
			if prediction.mode.uses(0) {
				used[prediction.ref_indices[0]] = true
				if prediction.ref_indices[0] == 2 {
					part := mb.partitions.parts[index].geometry
					third[int(prediction.mode == .bi)] += part.width * part.height / 64
				}
			}
		}
	}
	assert used == [true, true, true]!
	assert third == [36, 28]!

	for name, reason in {
		'alternate': 'AVC B reference list modifications are unsupported'
		'l1_two':    'High AVC B supports two L1 references only on an earlier dependent B'
		'other_op':  'AVC reference B marking operation is unsupported'
	} {
		bad := os.read_bytes(os.join_path(dir, 'b_three_l0_' + name + '.nal'))!
		avc_au_test_decode_reject(mut decoder, Sample{
			...b
			data: avc_au_test_pack([
				bad,
			], 4)
		}, reason)
	}
	mut bad_index := nal.clone()
	assert nal[7] == 0x7e
	bad_index[7] ^= 1 // Flip the first CABAC byte's LSB; this yields an out-of-range ref_idx.
	avc_au_test_decode_reject(mut decoder, Sample{
		...b
		data: avc_au_test_pack([
			bad_index,
		], 4)
	}, 'High AVC CABAC reference index exceeds the active reference list')
	mut bad_tail := nal.clone()
	bad_tail << u8(0x80)
	avc_au_test_decode_reject(mut decoder, Sample{
		...b
		data: avc_au_test_pack([
			bad_tail,
		], 4)
	}, 'invalid AVC CABAC trailing zero words')
	geometry_error := 'High AVC B with three L0 references requires a reference B with three past pictures and one future picture'
	mut nonref := nal.clone()
	nonref[0] &= 0x1f
	avc_au_test_decode_reject(mut decoder, Sample{
		...b
		data: avc_au_test_pack([
			nonref,
		], 4)
	}, geometry_error)
	mut two_past := before
	two_past.pocs[3] = AvcPoc0{16, 0, 16, 16}
	mut other := AvcDecoder{
		...decoder
		reference: two_past
	}
	avc_au_test_decode_reject(mut other, b, geometry_error)

	avc_au_test_picture(mut decoder, b, visible[4 * size..5 * size], coded[4 * full_size..5 * full_size])!
	after := decoder.reference or { return error('missing post-B references') }
	assert after.count == 3 && after.next_frame == 5 && after.b_group_end == 12
	assert after.frame_nums[..3] == [u32(4), 3, 1]
	assert after.frames[1] == before.frames[0] && after.frames[2] == before.frames[2]
	follow := avc_sample_nal(samples[6], 4)!
	mut follow_header := avc_cabac_vcl_reader(follow)!
	follow_slice := avc_cabac_b_header(mut follow_header, decoder.sps, decoder.pps, after,
		false)!
	assert follow_slice.poc.top == 10 && follow_slice.active_l0 == 2
	assert follow_slice.l0_slots[0] == 0 && after.pocs[0].top == 8
	avc_au_test_b_picture(mut decoder, samples[6], visible[5 * size..6 * size], coded[5 * full_size..6 * full_size])!
}

fn test_avc_au_strict_earlier_b_l1_and_following_pictures() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'b_earlier_l1', 8)!
	visible := os.read_bytes(os.join_path(dir, 'b_earlier_l1.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'b_earlier_l1_coded.yuv'))!
	size, full_size := 345600, 353280
	assert visible.len == 8 * size && coded.len == 8 * full_size
	mut decoder := new_avc_decoder(track)!
	for index, display in [0, 4, 2] {
		avc_au_test_picture(mut decoder, samples[index], visible[display * size..(display + 1) * size],
			coded[display * full_size..(display + 1) * full_size])!
	}

	before := decoder.reference or { return error('missing earlier B anchors') }
	early, late := samples[3], samples[4]
	early_nal := avc_sample_nal(early, 4)!
	mut header := avc_cabac_vcl_reader(early_nal)!
	slice := avc_cabac_b_header(mut header, decoder.sps, decoder.pps, before, false)!
	assert slice.earlier_leaf && slice.spatial_direct && slice.poc.top == 2
	assert slice.active_l0 == 1 && slice.active_l1 == 2
	assert before.pocs[slice.l0_slots[0]].top == 0
	assert before.pocs[slice.l1_slots[0]].top == 4 && before.pocs[slice.l1_slots[1]].top == 8
	assert avc_b_implicit_weights(0, 2, 4)! == AvcBWeights{32, 32}
	assert avc_b_implicit_weights(0, 2, 8)! == AvcBWeights{48, 16}

	mut below_reorder_bound := AvcDecoder{
		...decoder
		sps: Sps{
			...decoder.sps
			motion: AvcMotionPolicy{
				...decoder.sps.motion
				max_reorder: u32(1)
			}
		}
	}
	earlier_error := 'High AVC earlier B requires one past and two future references with spatial direct and reorder depth two'
	avc_au_test_decode_reject(mut below_reorder_bound, early, earlier_error)

	mut temporal := early_nal.clone()
	temporal[3] ^= 0x40 // direct_spatial_mv_pred_flag at NAL bit 25.
	avc_au_test_decode_reject(mut decoder, Sample{
		...early
		data: avc_au_test_pack([
			temporal,
		], 4)
	}, earlier_error)
	alternate := os.read_bytes(os.join_path(dir, 'b_earlier_l1_alternate.nal'))!
	avc_au_test_decode_reject(mut decoder, Sample{
		...early
		data: avc_au_test_pack([
			alternate,
		], 4)
	}, 'AVC B reference list modifications are unsupported')

	mut bad_index := early_nal.clone()
	assert bad_index[6] == 0x7e
	bad_index[6] ^= 0x40
	avc_au_test_decode_reject(mut decoder, Sample{
		...early
		data: avc_au_test_pack([
			bad_index,
		], 4)
	}, 'High AVC CABAC reference index exceeds the active reference list')
	mut bad_tail := early_nal.clone()
	bad_tail << u8(0x80)
	avc_au_test_decode_reject(mut decoder, Sample{
		...early
		data: avc_au_test_pack([
			bad_tail,
		], 4)
	}, 'invalid AVC CABAC trailing zero words')

	avc_au_test_b_picture(mut decoder, early, visible[size..2 * size], coded[full_size..2 * full_size])!
	assert decoder.earlier_b_used && !decoder.b_between_references
	avc_au_test_decode_reject(mut decoder, early, 'High AVC B already decoded the earlier picture in this reference group')
	mut bad_late := avc_sample_nal(late, 4)!
	bad_late << u8(0x80)
	avc_au_test_decode_reject(mut decoder, Sample{
		...late
		data: avc_au_test_pack([
			bad_late,
		], 4)
	}, 'invalid AVC CABAC trailing zero words')
	avc_au_test_b_picture(mut decoder, late, visible[3 * size..4 * size], coded[3 * full_size..4 * full_size])!
	assert decoder.earlier_b_used && decoder.b_between_references
	avc_au_test_decode_reject(mut decoder, late, 'High AVC B supports only one picture between the same anchors')

	for index, display in [7, 5, 6] {
		sample := samples[index + 5]
		show := visible[display * size..(display + 1) * size]
		full := coded[display * full_size..(display + 1) * full_size]
		if index < 2 {
			avc_au_test_picture(mut decoder, sample, show, full)!
			assert !decoder.earlier_b_used && !decoder.b_between_references
		} else {
			avc_au_test_b_picture(mut decoder, sample, show, full)!
		}
	}
}

fn test_avc_au_p_mmco1_pair_is_atomic_and_preserves_current_list() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'p_mmco1_pair', 6)!
	visible := os.read_bytes(os.join_path(dir, 'p_mmco1_pair.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'p_mmco1_pair_coded.yuv'))!
	size, full_size := 345600, 353280
	assert visible.len == 6 * size && coded.len == 6 * full_size
	mut decoder := new_avc_decoder(track)!
	for index, sample in samples[..4] {
		avc_au_test_picture(mut decoder, sample, visible[index * size..(index + 1) * size],
			coded[index * full_size..(index + 1) * full_size])!
	}
	before := decoder.reference or { return error('missing pre-marking P references') }
	assert before.count == 4 && before.next_frame == 4
	assert before.frame_nums == [u32(3), 2, 1, 0]!
	p, b := samples[4], samples[5]
	nal := avc_sample_nal(p, 4)!
	mut header := avc_cabac_vcl_reader(nal)!
	slice := avc_p_header(mut header, decoder.sps, decoder.pps, before.next_frame)!
	assert slice.poc.lsb == 10 && slice.mmco1_differences == [i64(4), 3]!
	slots := slice.modifications.slots(slice.active_refs, before, 1 << decoder.sps.frame_bits)!
	assert slice.active_refs == 2 && slots[..2] == [u8(0), 1]

	for name, reason in {
		'duplicate': 'AVC reference P MMCO 1 repeats a short-term target'
		'missing':   'AVC reference P MMCO 1 targets an unavailable short-term picture'
		'third':     'AVC reference P supports at most two MMCO 1 commands before termination'
		'other_op':  'AVC reference P marking operation is unsupported'
	} {
		bad := os.read_bytes(os.join_path(dir, 'p_mmco1_pair_' + name + '.nal'))!
		data := avc_au_test_pack([bad], 4)
		avc_au_test_decode_reject(mut decoder, Sample{ ...p, data: data }, reason)
	}
	truncated := avc_au_test_pack([nal[..5]], 4)
	avc_au_test_decode_reject(mut decoder, Sample{ ...p, data: truncated }, 'truncated or invalid codec bit field')
	mut bad_tail := nal.clone()
	bad_tail << u8(0x80)
	bad_data := avc_au_test_pack([bad_tail], 4)
	avc_au_test_decode_reject(mut decoder, Sample{ ...p, data: bad_data }, 'invalid AVC CABAC trailing zero words')

	current, full_current := visible[5 * size..], coded[5 * full_size..]
	next, full_next := visible[4 * size..5 * size], coded[4 * full_size..5 * full_size]
	mut alternate := decoder
	avc_au_test_picture(mut decoder, p, current, full_current)!
	after := decoder.reference or { return error('missing native P references after marking') }
	assert after.count == 3 && after.next_frame == 5 && !after.latest_b
	assert after.frame_nums[..3] == [u32(4), 3, 2]
	assert after.frames[1] == before.frames[0] && after.frames[2] == before.frames[1]
	assert after.col_zero[1] == before.col_zero[0] && after.col_zero[2] == before.col_zero[1]
	avc_au_test_b_picture(mut decoder, b, next, full_next)!

	// Remove both old references used by the current P. Its CABAC
	// payload is identical, while the dependent B uses the surviving pair.
	alt := os.read_bytes(os.join_path(dir, 'p_mmco1_pair_alternate.nal'))!
	mut alt_header := avc_cabac_vcl_reader(alt)!
	alt_slice := avc_p_header(mut alt_header, alternate.sps, alternate.pps, 4)!
	assert alt_slice.mmco1_differences == [i64(1), 2]!
	assert alt_header.data[(alt_header.pos + 7) / 8..] == header.data[(header.pos + 7) / 8..]
	alt_data := avc_au_test_pack([alt], 4)
	avc_au_test_picture(mut alternate, Sample{ ...p, data: alt_data }, current, full_current)!
	alt_refs := alternate.reference or {
		return error('missing alternate P references after marking')
	}

	assert alt_refs.count == 3 && alt_refs.frame_nums[..3] == [u32(4), 1, 0]
	assert alt_refs.frames[1] == before.frames[2] && alt_refs.frames[2] == before.frames[3]
	alt_visible := os.read_bytes(os.join_path(dir, 'p_mmco1_pair_alternate.yuv'))!
	alt_coded := os.read_bytes(os.join_path(dir, 'p_mmco1_pair_alternate_coded.yuv'))!
	avc_au_test_b_picture(mut alternate, b, alt_visible, alt_coded)!
	for pair in [[next, alt_visible], [full_next, alt_coded]] {
		mut differences := 0
		for index, value in pair[0] {
			differences += int(value != pair[1][index])
		}
		assert differences == 43295
	}
}

fn test_avc_au_native_p_mmco1_and_dependent_b() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	size, full_size := 345600, 353280
	for pyramid in ['normal', 'strict'] {
		name := 'p_mmco1_' + pyramid
		track, samples := avc_au_test_load(dir, name, 6)!
		visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
		coded := os.read_bytes(os.join_path(dir, name + '_coded.yuv'))!
		assert visible.len == 6 * size && coded.len == 6 * full_size
		mut decoder := new_avc_decoder(track)!
		for i, display in [0, 3, 1, 2, 5, 4] {
			sample := samples[i]
			want := visible[display * size..(display + 1) * size]
			full := coded[display * full_size..(display + 1) * full_size]
			if i == 4 {
				before := decoder.reference or {
					return error('missing references before P marking')
				}

				assert before.frame_nums[..before.count] == [u32(2), 1, 0]
				assert decoder.b_between_references
				nal := avc_sample_nal(sample, 4)!
				mut bits := avc_cabac_vcl_reader(nal)!
				slice := avc_p_header(mut bits, decoder.sps, decoder.pps, before.next_frame)!
				assert slice.poc.lsb == 10 && slice.active_refs == 2
				slots := slice.modifications.slots(2, before, 1 << decoder.sps.frame_bits)!
				if pyramid == 'strict' {
					assert slice.mmco1_differences == [i64(1), 0]! && slots[..2] == [u8(1), 2]
					avc_au_test_p_mmco1_controls(decoder, dir, sample, samples[5], nal,
						bits, want, full, visible[4 * size..5 * size], coded[4 * full_size..5 * full_size])!
				} else {
					assert slice.mmco1_differences == [i64(3), 0]! && slots[..2] == [u8(1), 0]
				}
				avc_au_test_picture(mut decoder, sample, want, full)!
				after := decoder.reference or { return error('missing references after P marking') }
				assert after.next_frame == 4 && after.count == 3
				assert after.frame_nums[..after.count] == if pyramid == 'strict' {
					[u32(3), 1, 0]
				} else {
					[u32(3), 2, 1]
				}
				assert !after.latest_b && !decoder.b_between_references
			} else if i in [3, 5] {
				avc_au_test_b_picture(mut decoder, sample, want, full)!
			} else {
				avc_au_test_picture(mut decoder, sample, want, full)!
			}
		}
	}
}

fn avc_au_test_p_mmco1_controls(decoder AvcDecoder, dir string, p Sample, b Sample,
	nal []u8, native Bits, p_visible []u8, p_coded []u8, b_visible []u8, b_coded []u8) ! {
	mut check := decoder
	for name, reason in {
		'unavailable': 'AVC reference P MMCO 1 targets an unavailable short-term picture'
		'long_term':   'AVC reference P marking operation is unsupported'
		'empty':       'AVC reference P marking operation is unsupported'
	} {
		bad := os.read_bytes(os.join_path(dir, 'p_mmco1_' + name + '.nal'))!
		avc_au_test_decode_reject(mut check, Sample{
			...p
			data: avc_au_test_pack([
				bad,
			], 4)
		}, reason)
	}
	avc_au_test_decode_reject(mut check, Sample{
		...p
		data: avc_au_test_pack([nal[..5]], 4)
	}, 'truncated or invalid codec bit field')
	mut bad_tail := nal.clone()
	bad_tail << u8(0x80)
	avc_au_test_decode_reject(mut check, Sample{
		...p
		data: avc_au_test_pack([
			bad_tail,
		], 4)
	}, 'invalid AVC CABAC trailing zero words')

	mut both := decoder
	chained := os.read_bytes(os.join_path(dir, 'p_mmco1_chained.nal'))!
	avc_au_test_picture(mut both, Sample{ ...p, data: avc_au_test_pack([chained], 4) },
		p_visible, p_coded)!
	both_refs := both.reference or { return error('missing P references after two removals') }
	assert both_refs.frame_nums[..both_refs.count] == [u32(3), 1]

	alt := os.read_bytes(os.join_path(dir, 'p_mmco1_alternate.nal'))!
	mut alt_bits := avc_cabac_vcl_reader(alt)!
	alt_slice := avc_p_header(mut alt_bits, check.sps, check.pps, 3)!
	assert alt_slice.mmco1_differences == [i64(3), 0]!
	assert alt_bits.data[(alt_bits.pos + 7) / 8..] == native.data[(native.pos + 7) / 8..]
	// The alternate P predicts from the IDR it will remove; P pixels must match.
	avc_au_test_picture(mut check, Sample{ ...p, data: avc_au_test_pack([alt], 4) }, p_visible,
		p_coded)!
	refs := check.reference or { return error('missing references after alternate P marking') }
	assert refs.frame_nums[..refs.count] == [u32(3), 2, 1]
	alt_visible := os.read_bytes(os.join_path(dir, 'p_mmco1_alternate.yuv'))!
	alt_coded := os.read_bytes(os.join_path(dir, 'p_mmco1_alternate_coded.yuv'))!
	avc_au_test_b_picture(mut check, b, alt_visible, alt_coded)!
	for original, changed in {
		'visible': [b_visible, alt_visible]
		'coded':   [b_coded, alt_coded]
	} {
		assert changed[0].len == changed[1].len, original
		mut difference := 0
		for index, value in changed[0] {
			difference += int(value != changed[1][index])
		}
		assert difference == 2853
	}
}

fn avc_au_test_mmco_sample(dir string, name string, template Sample) !Sample {
	nal := os.read_bytes(os.join_path(dir, 'mmco1_' + name + '.nal'))!
	return Sample{
		...template
		data: avc_au_test_pack([nal], 4)
	}
}

fn test_avc_au_mmco1_commits_after_b_and_preserves_surviving_picnums() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'reference_b', 4)!
	visible := os.read_bytes(os.join_path(dir, 'reference_b.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'reference_b_coded.yuv'))!
	size, full_size := 345600, 353280
	mut decoder := new_avc_decoder(track)!
	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	avc_au_test_picture(mut decoder, samples[1], visible[3 * size..], coded[3 * full_size..])!
	anchors := decoder.reference or { return error('missing MMCO 1 anchors') }

	for name, reason in {
		'unavailable': 'AVC reference B MMCO 1 targets an unavailable short-term picture'
		'long_term':   'AVC reference B marking operation is unsupported'
		'repeated':    'AVC reference B MMCO 1 repeats a short-term target'
	} {
		bad := avc_au_test_mmco_sample(dir, name, samples[2])!
		avc_au_test_decode_reject(mut decoder, bad, reason)
	}

	idr_mark := avc_au_test_mmco_sample(dir, 'remove_idr', samples[2])!
	nal := avc_sample_nal(idr_mark, 4)!
	mut header := avc_cabac_vcl_reader(nal)!
	plan := avc_cabac_b_header(mut header, decoder.sps, decoder.pps, anchors, true)!
	assert plan.marking.remove_slots[0] == 1 && plan.l0_slots[0] == 1
	native_nal := avc_sample_nal(samples[2], 4)!
	mut native_header := avc_cabac_vcl_reader(native_nal)!
	avc_cabac_b_header(mut native_header, decoder.sps, decoder.pps, anchors, true)!
	assert header.data[(header.pos + 7) / 8..] == native_header.data[(native_header.pos + 7) / 8..]
	truncated := avc_au_test_pack([nal[..nal.len - 1]], 4)
	avc_au_test_decode_reject(mut decoder, Sample{ ...idr_mark, data: truncated }, 'truncated or invalid codec bit field')

	mut remove_p := decoder
	avc_au_test_picture(mut decoder, idr_mark, visible[size..2 * size], coded[full_size..2 * full_size])!
	stored := decoder.reference or { return error('missing reference after MMCO 1') }
	assert stored.count == 2 && stored.next_frame == 3 && stored.latest_b
	assert stored.frame_nums[..stored.count] == [u32(2), 1]
	assert stored.frames[1] == anchors.frames[0] && stored.col_zero[1] == anchors.col_zero[0]
	avc_au_test_b_picture(mut decoder, samples[3], visible[2 * size..3 * size], coded[2 * full_size..3 * full_size])!

	p_mark := avc_au_test_mmco_sample(dir, 'remove_p', samples[2])!
	avc_au_test_picture(mut remove_p, p_mark, visible[size..2 * size], coded[full_size..2 * full_size])!
	gap := remove_p.reference or { return error('missing references after removing frame 1') }
	assert gap.count == 2 && gap.next_frame == 3 && gap.frame_nums[..gap.count] == [u32(2), 0]
	assert gap.b_group_end == 6
	avc_au_test_decode_reject(mut remove_p, samples[3], 'AVC B picture order does not lie strictly between its anchors')

	p_template := Sample{
		...samples[3]
		pts: 2 * samples[1].pts - samples[3].pts
	}
	bad_p := avc_au_test_mmco_sample(dir, 'follow_removed', p_template)!
	avc_au_test_decode_reject(mut remove_p, bad_p, 'AVC P reference list modification selects a missing short-term picture')
	good_p := avc_au_test_mmco_sample(dir, 'follow_surviving', p_template)!
	// POC 4 and 6 fail the post-group order check even after POC 6 was removed.
	for change in [u8(0x06), 0x07] {
		mut early := avc_sample_nal(good_p, 4)!.clone()
		early[2] ^= change
		avc_au_test_decode_reject(mut remove_p, Sample{
			...p_template
			data: avc_au_test_pack([
				early,
			], 4)
		}, 'AVC P picture order does not follow the reference B group')
	}
	avc_au_test_picture(mut remove_p, good_p, visible[..size], coded[..full_size])!
	after := remove_p.reference or { return error('missing references after following P') }
	assert after.frame_nums[..after.count] == [u32(3), 2, 0] && after.next_frame == 4
}

fn test_avc_reference_b_colocated_mask_prefers_l0_when_both_are_used() {
	mut l0 := avc_motion_grid(1, 1)
	mut l1 := avc_motion_grid(1, 1)
	l0.store(AvcPartition{0, 0, 4, 4}, AvcMotion{4, 0})
	l1.store(AvcPartition{0, 0, 4, 4}, AvcMotion{})
	l1.store(AvcPartition{12, 0, 4, 4}, AvcMotion{})
	l0.store(AvcPartition{0, 12, 4, 4}, AvcMotion{})
	l1.store(AvcPartition{0, 12, 4, 4}, AvcMotion{4, 0})
	assert avc_colocated_zero_masks(l0, l1, 1, 1) == [u8(6)]
}

fn test_avc_reference_b_window_evicts_by_decode_order_and_wraps_frame_num() ! {
	// The POC 6 anchor is older in decode order than the reference B at POC 2.
	mut decoder := AvcDecoder{
		sps: Sps{
			max_refs:   2
			frame_bits: 4
		}
	}
	mut previous := AvcReference{
		count:      2
		next_frame: 15
		latest_b:   true
	}
	previous.frame_nums[0] = 14
	previous.frame_nums[1] = 13
	previous.pocs[0] = AvcPoc0{2, 0, 2, 2}
	previous.pocs[1] = AvcPoc0{6, 0, 6, 6}
	previous.col_zero[0] = [u8(1)]
	previous.col_zero[1] = [u8(2)]
	visible := decoder.store_avc_reference(AvcDecodedPicture{
		frame:    VideoFrame{
			y: [u8(42)]
		}
		poc:      AvcPoc0{12, 0, 12, 12}
		col_zero: [u8(3)]
	}, previous, false)!
	assert visible.y == [u8(42)]
	stored := decoder.reference or { return error('missing new reference window') }
	assert stored.next_frame == 0 && stored.count == 2 && !stored.latest_b
	assert stored.pocs[0].top == 12 && stored.pocs[1].top == 2
	assert stored.col_zero[0] == [u8(3)] && stored.col_zero[1] == [u8(1)]
	assert stored.frames[0].y == [u8(42)]
}

fn test_avc_au_x264_shifted_default_reorders_p_l0_after_b() ! {
	dir := os.getenv('NICO_AVC_ACCESS_UNIT_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'default_x264_shifted', 8)!
	visible := os.read_bytes(os.join_path(dir, 'default_x264_shifted.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'default_x264_shifted_coded.yuv'))!
	size, full_size := 345600, 353280
	assert visible.len == 8 * size && coded.len == 8 * full_size
	mut decoder := new_avc_decoder_with_options(track, AvcDecoderOptions{
		allow_x264_cabac_padding_bit: true
	})!
	for i, display in [0, 2] {
		avc_au_test_picture(mut decoder, samples[i], visible[display * size..(display + 1) * size],
			coded[display * full_size..(display + 1) * full_size])!
	}
	avc_au_test_b_picture(mut decoder, samples[2], visible[size..2 * size], coded[full_size..2 * full_size])!
	p := samples[3]
	anchors := decoder.reference or { return error('missing anchors before modified P list') }
	assert anchors.count == 2 && anchors.next_frame == 2 && decoder.b_between_references
	vcl := avc_sample_nal(p, 4)!
	mut header := avc_cabac_vcl_reader(vcl)!
	slice := avc_p_header(mut header, decoder.sps, decoder.pps, anchors.next_frame)!
	slots := slice.modifications.slots(slice.active_refs, anchors, 1 << decoder.sps.frame_bits)!
	assert slice.active_refs == 3 && slice.modifications.count == 3
	assert slots[..3] == [u8(0), 0, 1]
	assert slice.weights.entries[0] == AvcPredWeights{}
	assert slice.weights.entries[1] == AvcPredWeights{
		y: AvcPredWeight{
			offset: -1
		}
	}
	assert slice.weights.entries[2] == AvcPredWeights{}

	// Turn the first command from idc 0 to idc 2. The rest of the P, and the
	// fact that the preceding non-reference B was consumed, stay in place.
	mut long_term := vcl.clone()
	assert long_term[3] & 0x1c == 0x1c
	long_term[3] ^= 0x10
	avc_au_test_decode_reject(mut decoder, Sample{
		...p
		data: avc_au_test_pack([
			long_term,
		], 4)
	}, 'AVC P long-term reference list modification is unsupported')

	mut control_decoder := decoder
	control_prefix := os.join_path(dir, 'default_x264_shifted_l0_control')
	control_nal := os.read_bytes(control_prefix + '.nal')!
	control_visible := os.read_bytes(control_prefix + '.yuv')!
	control_coded := os.read_bytes(control_prefix + '_coded.yuv')!
	avc_au_test_picture(mut control_decoder, Sample{
		...p
		data: avc_au_test_pack([
			control_nal,
		], 4)
	}, control_visible, control_coded)!
	mut control_header := avc_cabac_vcl_reader(control_nal)!
	control_slice := avc_p_header(mut control_header, decoder.sps, decoder.pps, anchors.next_frame)!
	control_slots := control_slice.modifications.slots(control_slice.active_refs, anchors,
		1 << decoder.sps.frame_bits)!
	assert control_slots[..3] == [u8(0), 1, 1] && control_slice.weights == slice.weights
	cabac_start := (header.pos + 7) / 8
	assert header.pos == control_header.pos
	assert header.data[cabac_start..] == control_header.data[cabac_start..]

	display := samples.filter(it.pts < p.pts).len
	assert display == 5
	native := visible[display * size..(display + 1) * size]
	avc_au_test_picture(mut decoder, p, native, coded[display * full_size..(display + 1) * full_size])!
	assert avc_b_test_plane_changes(native, control_visible) == [5067, 1420, 1354]
	after := decoder.reference or { return error('missing reference after modified P list') }
	assert after.count == 3 && after.next_frame == 3 && !decoder.b_between_references
	assert after.pocs[0].top == 10 && after.pocs[1] == anchors.pocs[0]
		&& after.pocs[2] == anchors.pocs[1]
	assert after.frames[1] == anchors.frames[0] && after.frames[2] == anchors.frames[1]

	next_vcl := avc_sample_nal(samples[4], 4)!
	assert next_vcl[0] == 0x41
	mut next_header := avc_cabac_vcl_reader(next_vcl)!
	first_mb := next_header.ue()!
	next_type := next_header.ue()!
	assert first_mb == 0 && next_type == 6
	avc_au_test_decode_reject(mut decoder, samples[4], 'nonzero codec alignment padding')

	// Inspect the original seventh packet's header independently of the
	// rejected earlier B. This is a syntax check, not a successful decode.
	poc14 := avc_sample_nal(samples[6], 4)!
	assert poc14[0] == 0x41 && poc14.last() == 0xa9
	mut poc14_bits := avc_cabac_vcl_reader(poc14)!
	poc14_slice := avc_p_header(mut poc14_bits, decoder.sps, decoder.pps, 4)!
	assert poc14_slice.poc.lsb == 14 && poc14_slice.active_refs == 4
	assert poc14_slice.mmco1_differences == [i64(3), 0]!
}

fn test_cabac_b_native_explicit_list0_list1() ! {
	dir := os.getenv('NICO_AVC_CABAC_B_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'explicit-b', 4)!
	assert samples.map(it.dts) == [i64(0), 512, 1024, 1536]
	assert samples.map(it.pts) == [i64(512), 1536, 1024, 2048]
	assert samples.map(it.sync) == [true, false, false, false]
	visible := os.read_bytes(os.join_path(dir, 'explicit-b.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'explicit-b-coded.yuv'))!
	size, full_size := 345600, 353280
	assert visible.len == 4 * size && coded.len == 4 * full_size
	mut decoder := new_avc_decoder(track)!
	b := samples[2]
	avc_au_test_decode_reject(mut decoder, b, 'High AVC B picture requires two decoded reference anchors')
	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	avc_au_test_decode_reject(mut decoder, b, 'High AVC B picture requires exactly two decoded reference anchors')
	avc_au_test_picture(mut decoder, samples[1], visible[2 * size..3 * size], coded[2 * full_size..3 * full_size])!
	before := decoder.reference or { return error('missing B reference anchors') }
	assert before.pocs[0].top == 4 && before.pocs[1].top == 0
	assert before.next_frame == 2 && before.count == 2
	vcl := avc_sample_nal(b, 4)!
	assert vcl[0] == 1 && vcl.last() == 0x80
	assert avc_b_test_native_syntax(decoder, before, vcl, 18, 2, [776, 144, 0, 0, 0, 0, 0, 0, 0]!)!.len == 0
	avc_au_test_decode_reject(mut decoder, Sample{ ...b, sync: true }, 'AVC non-reference B is not a sync picture')
	avc_au_test_decode_reject(mut decoder, Sample{
		...b
		data: avc_au_test_pack([[u8(9), 0x30], vcl], 4)
	}, 'AVC access unit delimiter excludes the picture type')
	assert avc_sample_nal(Sample{
		...b
		data: avc_au_test_pack([
			[u8(9), 0x50],
			vcl,
		], 4)
	}, 4)! == vcl
	// FFmpeg trace_headers bit positions include the NAL header.
	for bit, message in {
		18: 'AVC B frame_num does not follow its reference anchors'
		21: 'AVC B picture order does not lie strictly between its anchors'
		25: 'AVC B reference list modifications are unsupported'
		26: 'AVC B reference list modifications are unsupported'
	} {
		mut changed := vcl.clone()
		changed[bit / 8] ^= u8(1 << (7 - bit % 8))
		avc_au_test_decode_reject(mut decoder, Sample{
			...b
			data: avc_au_test_pack([
				changed,
			], 4)
		}, message)
	}
	mut padding := vcl.clone()
	padding[padding.len - 1] |= 1
	bad_tail := Sample{
		...b
		data: avc_au_test_pack([padding], 4)
	}
	avc_au_test_decode_reject(mut decoder, bad_tail, 'nonzero codec alignment padding')
	mut compatibility := AvcDecoder{
		...decoder
		options: AvcDecoderOptions{
			allow_x264_cabac_padding_bit: true
		}
	}
	avc_au_test_decode_reject(mut compatibility, bad_tail, 'nonzero codec alignment padding')
	avc_b_test_excluded_headers(decoder, before, vcl)!
	mut no_b := decoder
	mut uni_only := avc_b_test_far_anchor(decoder)!
	avc_au_test_pixels(uni_only.decode(b)!, visible[size..2 * size], 360)
	avc_au_test_pixels(avc_cabac_b_picture(vcl, b, decoder.sps, decoder.pps, before, decoder.options,
		false)!.frame, coded[full_size..2 * full_size], 368)
	after_bad := decoder.reference or { return error('missing references after B rejection') }
	assert after_bad == before && !decoder.b_between_references
	original := b.data.clone()
	frame := decoder.decode(b)!
	assert b.data == original
	assert frame.pts == b.pts && frame.timescale == b.timescale
	avc_au_test_pixels(frame, visible[size..2 * size], 360)
	filter_control := os.read_bytes(os.join_path(dir, 'explicit-b-unfiltered.yuv'))!
	assert filter_control.len == visible.len
	mut changed := 0
	for i in size .. 2 * size {
		changed += int(filter_control[i] != visible[i])
	}
	assert changed == 1482
	assert frame.y != before.frames[0].y[..frame.y.len]
	assert frame.y != before.frames[1].y[..frame.y.len]
	after := decoder.reference or { return error('missing references after B decode') }
	assert after == before && decoder.b_between_references
	avc_au_test_decode_reject(mut decoder, b, 'High AVC B supports only one picture between the same anchors')
	avc_au_test_picture(mut decoder, samples[3], visible[3 * size..], coded[3 * full_size..])!
	avc_au_test_picture(mut no_b, samples[3], visible[3 * size..], coded[3 * full_size..])!
	final := decoder.reference or { return error('missing references after follow-on P') }
	assert decoder.reference == no_b.reference
	assert final.next_frame == 3 && final.pocs[0].top == 6 && final.pocs[1].top == 4
	assert !decoder.b_between_references
	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	after_reset := decoder.reference or { return error('missing IDR reference after reset') }
	assert after_reset.count == 1 && after_reset.next_frame == 1 && after_reset.pocs[0].top == 0
}

struct AvcBTestMacroblock {
	position       int
	mode           u8
	luma_pattern   int
	chroma_pattern int
	transform8x8   bool
	qp_delta       int
	qp             int
	cb_ac          bool
	cr_ac          bool
	vectors        [2]AvcMotion
	colocated      u8
	predicted_mode AvcCabacBMode
	mb_type        int
	partitions     AvcBPartitions
	predictions    [4]AvcBPrediction
}

// Exercise the range check with synthetic decoder metadata while keeping
// each native packet, its CABAC syntax and its anchor pixels unchanged.
fn avc_b_test_far_anchor(decoder AvcDecoder) !AvcDecoder {
	stored := decoder.reference or { return error('missing reference for POC range test') }
	mut pocs := stored.pocs
	pocs[0] = AvcPoc0{
		...pocs[0]
		top:    32768
		bottom: 32768
	}
	return AvcDecoder{
		...decoder
		reference: AvcReference{
			...stored
			pocs: pocs
		}
		pps:       Pps{
			...decoder.pps
			weighted_bipred: 2
		}
	}
}

fn avc_b_test_native_syntax(decoder AvcDecoder, reference AvcReference, nal []u8,
	expected_slice_qp int, poc int, expected_modes [9]int) ![]AvcBTestMacroblock {
	mut header := avc_cabac_vcl_reader(nal)!
	sps := decoder.sps
	slice := avc_cabac_b_header(mut header, sps, decoder.pps, reference, nal[0] & 0x60 != 0)!
	assert slice.qp == expected_slice_qp && slice.deblock.enabled
	assert slice.poc == AvcPoc0{u32(poc), 0, poc, poc}
	blocks := sps.mb_width * sps.mb_height
	assert blocks == 920
	mut a := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, blocks)!)!
	mut models := avc_cabac_b_models(slice.qp)
	mut skip := avc_cabac_skip_contexts(.b, 0, slice.qp)!
	mut deltas := avc_b_motion_grids(sps.mb_width, sps.mb_height)
	mut motion := avc_b_motion_grids(sps.mb_width, sps.mb_height)
	mut states := []AvcCabacBState{len: blocks}
	mut counts := [9]int{}
	mut modes := []u8{len: blocks * 16, init: avc_intra4_dc}
	mut y := avc_plane(sps.mb_width, sps.mb_height, 16)
	mut cb := avc_plane(sps.mb_width, sps.mb_height, 8)
	mut cr := avc_plane(sps.mb_width, sps.mb_height, 8)
	mut residuals := []AvcBTestMacroblock{}
	mut qp := slice.qp
	mut previous_delta := 0
	for pos in 0 .. blocks {
		left := if pos % sps.mb_width != 0 { states[pos - 1] } else { AvcCabacBState{} }
		above := if pos >= sps.mb_width { states[pos - sps.mb_width] } else { AvcCabacBState{} }
		mb_type := models.b_mode(mut a, mut skip, left, above, pos)!
		mode := mb_type.mode
		counts[int(mode)]++
		neighbors := AvcCabacINeighbors{left.AvcCabacIState, above.AvcCabacIState}
		if mode.intra_kind() != .none {
			state, next_qp, delta := avc_cabac_apply_intra(mut a, mut models, mode.intra_kind(),
				decoder.pps, .b, neighbors, pos % sps.mb_width, pos / sps.mb_width, qp,
				previous_delta, mut modes, mut y, mut cb, mut cr)!
			qp = next_qp
			previous_delta = delta
			states[pos] = AvcCabacBState{
				AvcCabacIState: state
				mode:           mode
			}
			avc_b_store_motion(mode, avc_p_partition(pos, sps.mb_width, 0, 0), [2]AvcMotion{},
				[2]u8{}, mut motion)
			residuals << AvcBTestMacroblock{
				position:       pos
				mode:           u8(mode)
				luma_pattern:   state.pattern.luma
				chroma_pattern: state.pattern.chroma
				transform8x8:   state.transform8x8
				qp_delta:       delta
				qp:             qp
				cb_ac:          state.cb_ac != 0
				cr_ac:          state.cr_ac != 0
				mb_type:        mb_type.code
			}
			a.end_macroblock(pos + 1 == blocks)!
			continue
		}
		partitions := models.b_partitions(mut a, mb_type, pos, sps.mb_width)!
		colocated := if partitions.has_direct {
			avc_b_direct_colocated(slice, sps, reference, pos)!
		} else {
			u8(0)
		}
		mvds := models.b_mvd(mut a, partitions, [slice.active_l0, slice.active_l1]!, mut
			deltas)!
		if expected_modes[2] == 0 && expected_modes[3] == 0 && expected_modes[4] == 0
			&& expected_modes[5] == 0 && expected_modes[6] == 0 {
			for pair in mvds.vectors {
				assert pair[0] == AvcMotion{} && pair[1] == AvcMotion{}
			}
		}
		base := if mode.is_direct() {
			avc_b_spatial_prediction(avc_p_partition(pos, sps.mb_width, 0, 0), motion)
		} else {
			AvcBPrediction{}
		}
		preds := avc_b_partition_predictions(partitions, pos, sps.mb_width, colocated,
			mvds, mut motion)
		first := if mode.is_direct() { base } else { preds[0] }
		res := if mode == .skip {
			AvcCabacInterResidual{}
		} else {
			models.inter_residual(mut a, decoder.pps.transform8x8, neighbors, previous_delta)!
		}
		previous_delta = res.qp_delta
		qp = avc_qp_after_delta(qp, res.qp_delta)
		states[pos] = AvcCabacBState{
			AvcCabacIState: res.state()
			mode:           mode
		}
		if mode.is_direct() || mode in [.split, .sub8] || res.pattern != 0
			|| res.chroma_pattern != 0 || mvds.ref_indices.any(it[0] != 0 || it[1] != 0) {
			residuals << AvcBTestMacroblock{
				position:       pos
				mode:           u8(mode)
				luma_pattern:   res.pattern
				chroma_pattern: res.chroma_pattern
				transform8x8:   res.transform8x8
				qp_delta:       res.qp_delta
				qp:             qp
				cb_ac:          res.chroma.cb_ac.flags != 0
				cr_ac:          res.chroma.cr_ac.flags != 0
				vectors:        first.vectors
				colocated:      colocated
				predicted_mode: first.mode
				mb_type:        mb_type.code
				partitions:     partitions
				predictions:    preds
			}
		}
		a.end_macroblock(pos + 1 == blocks)!
	}
	assert counts == expected_modes
	return residuals
}

fn test_cabac_b_native_luma_and_chroma_residuals() ! {
	dir := os.getenv('NICO_AVC_CABAC_B_TESTDATA')
	if dir == '' {
		return
	}
	size, full_size := 345600, 353280
	_, control := avc_au_test_load(dir, 'explicit-b', 4)!
	zero := os.read_bytes(os.join_path(dir, 'explicit-b.yuv'))!
	for name, transform8x8 in {
		'residual-b-4x4': false
		'residual-b-8x8': true
	} {
		track, samples := avc_au_test_load(dir, name, 4)!
		for anchor in [0, 1, 3] {
			assert samples[anchor].data == control[anchor].data
		}
		visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
		coded := os.read_bytes(os.join_path(dir, name + '-coded.yuv'))!
		unfiltered := os.read_bytes(os.join_path(dir, name + '-unfiltered.yuv'))!
		assert visible.len == unfiltered.len && visible.len == 4 * size
			&& coded.len == 4 * full_size
		mut decoder := new_avc_decoder(track)!
		avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
		avc_au_test_picture(mut decoder, samples[1], visible[2 * size..3 * size], coded[2 * full_size..3 * full_size])!
		before := decoder.reference or { return error('missing residual B anchors') }
		b := samples[2]
		vcl := avc_sample_nal(b, 4)!
		trace := avc_b_test_native_syntax(decoder, before, vcl, 18, 2, [776, 144, 0, 0, 0, 0, 0,
			0, 0]!)!
		assert trace.len == 1
		entry := trace[0]
		assert entry.position == 165 && entry.transform8x8 == transform8x8
		assert entry.luma_pattern == if transform8x8 {
			15
		} else {
			1
		}
		assert entry.chroma_pattern == 2 && entry.cb_ac && entry.cr_ac
		assert entry.qp_delta == 0 && entry.qp == 18
		mut padding := vcl.clone()
		padding[padding.len - 1] |= 1
		assert padding.last() != vcl.last()
		avc_au_test_decode_reject(mut decoder, Sample{
			...b
			data: avc_au_test_pack([
				padding,
			], 4)
		}, 'nonzero codec alignment padding')
		avc_au_test_pixels(avc_cabac_b_picture(vcl, b, decoder.sps, decoder.pps, before,
			decoder.options, false)!.frame, coded[full_size..2 * full_size], 368)
		out := decoder.decode(b)!
		avc_au_test_pixels(out, visible[size..2 * size], 360)
		assert out.pts == b.pts && out.timescale == b.timescale
		after := decoder.reference or { return error('missing anchors after residual B') }
		assert after == before && decoder.b_between_references
		mut expected_changes := [16, 11, 13]
		if transform8x8 {
			expected_changes = [256, 64, 64]
		}
		assert avc_b_test_plane_changes(visible[size..2 * size], zero[size..2 * size]) == expected_changes
		expected_filter := [850, 270, 362]
		assert avc_b_test_plane_changes(visible[size..2 * size], unfiltered[size..2 * size]) == expected_filter
		avc_au_test_picture(mut decoder, samples[3], visible[3 * size..], coded[3 * full_size..])!
		assert !decoder.b_between_references
	}
}

fn avc_b_test_plane_changes(a []u8, b []u8) []int {
	bounds := [0, 230400, 288000, 345600]!
	mut changes := [0, 0, 0]
	for plane in 0 .. 3 {
		for index in bounds[plane] .. bounds[plane + 1] {
			changes[plane] += int(a[index] != b[index])
		}
	}
	return changes
}

fn avc_b_test_excluded_headers(decoder AvcDecoder, reference AvcReference, nal []u8) ! {
	for compatibility, reason in {
		u8(0x04): 'AVC sequence profile constraints exclude B slices'
		u8(0x80): 'AVC sequence profile constraints exclude B slices'
		u8(0x10): 'AVC sequence VUI excludes picture reordering'
	} {
		sps := Sps{
			...decoder.sps
			compatibility: compatibility
			motion:        AvcMotionPolicy{}
		}
		mut header := avc_cabac_vcl_reader(nal)!
		if _ := avc_cabac_b_header(mut header, sps, decoder.pps, reference, false) {
			assert false, 'accepted profile constraint that excludes this B slice'
		} else {
			assert err.msg() == reason
		}
	}
}

fn test_avc_b_distinguishes_skip_and_direct_prefixes() ! {
	for first, expected in {
		u8(0x00): AvcCabacBMode.skip
		u8(0xfb): AvcCabacBMode.direct
	} {
		mut a := avc_cabac_start(Bits{ data: [first, u8(0)] }, 16)!
		mut skip := avc_cabac_skip_contexts(.b, 0, 18)!
		mut models := avc_cabac_b_models(18)
		assert models.b_mode(mut a, mut skip, AvcCabacBState{}, AvcCabacBState{}, 0)!.mode == expected
		state := AvcCabacBState{
			AvcCabacIState: AvcCabacInterResidual{}.state()
			mode:           expected
		}
		assert state.skip_neighbor() == (expected == .direct)
		assert !state.type_neighbor() && state.pattern.present
	}
	mut a := avc_b_test_type_cabac(0xd714d9)!
	mut skip := avc_cabac_skip_contexts(.b, 0, 18)!
	mut models := avc_cabac_b_models(18)
	assert models.b_mode(mut a, mut skip, AvcCabacBState{}, AvcCabacBState{}, 0)! == AvcCabacBType{.sub8, 22}
	assert a.bits.pos == 14
}

fn test_avc_b_intra_prefixes_and_pcm_rejection() ! {
	// Independent arithmetic vectors at QP 18, init_idc=0, no neighbours.
	// The two I16 vectors differ in luma AC and prediction mode.
	for i, payload in [[u8(0xde), 0xa7, 0x29, 0x38], [u8(0xdd), 0x86, 0xed, 0x74],
		[u8(0xde), 0x65, 0x38, 0x50], [u8(0xde), 0x69, 0x5d, 0xc0]] {
		mut a := avc_cabac_start(Bits{ data: payload }, 32)!
		mut skip := avc_cabac_skip_contexts(.b, 0, 18)!
		mut models := avc_cabac_b_models(18)
		if i == 3 {
			if _ := models.b_mode(mut a, mut skip, AvcCabacBState{}, AvcCabacBState{},
				0)
			{
				assert false, 'accepted unsupported B I_PCM'
			} else {
				assert err.msg() == 'High AVC CABAC B I_PCM is unsupported at macroblock 0'
				assert a.bits.pos == 16
			}
			continue
		}
		kind := models.b_mode(mut a, mut skip, AvcCabacBState{}, AvcCabacBState{}, 0)!
		if i == 0 {
			assert kind == AvcCabacBType{.intra_nxn, 23} && a.bits.pos == 16
		} else {
			assert kind == AvcCabacBType{.intra_i16, 24}
		}
		state := AvcCabacBState{
			AvcCabacIState: AvcCabacInterResidual{}.state()
			mode:           kind.mode
		}
		assert state.skip_neighbor() && state.type_neighbor()
	}
}

fn test_avc_b_mvd_context_masks_unused_list() ! {
	// Independent arithmetic check with the same binstream and different
	// left neighbours. The x/y first bins have separate context increments.
	for list, expected in [AvcMotion{
		x: 1
		y: -1
	}, AvcMotion{
		x: 1
		y: 8
	}]! {
		mut deltas := avc_b_motion_grids(2, 1)
		deltas[list].store(avc_p_partition(0, 2, 0, 0), AvcMotion{-3, 33})
		mut a := avc_cabac_start(Bits{ data: [u8(0x1d), 0x2c, 0x00] }, 16)!
		mut models := avc_cabac_b_models(18)
		partitions := AvcCabacBType{.l1, 2}.explicit_partitions(1, 2)
		mvd := models.b_mvd(mut a, partitions, [1, 1]!, mut deltas)!
		assert mvd.vectors[0][0] == AvcMotion{} && mvd.vectors[0][1] == expected
	}
}

fn test_avc_b_motion_keeps_other_list_neighbor_available() {
	part := avc_p_partition(4, 3, 0, 0)
	mut grid := avc_b_motion_grids(3, 2)
	a := AvcMotion{9, -5}
	d := AvcMotion{-7, 11}
	avc_b_predict_motion(.l1, avc_p_partition(3, 3, 0, 0), [AvcMotion{}, a]!, [2]u8{}, mut
		grid)
	avc_b_predict_motion(.l1, avc_p_partition(0, 3, 0, 0), [AvcMotion{}, d]!, [2]u8{}, mut
		grid)
	grid[1].store_cell(avc_p_partition(1, 3, 0, 0), AvcMotionCell{ ready: true, intra: true })
	// C is absent, so D supplies the second matching candidate.
	without_c := avc_b_predict_motion(.l1, part, [2]AvcMotion{}, [2]u8{}, mut grid)
	assert without_c[1] == AvcMotion{}
	// Decoding an L0-only C keeps it available to L1 with refIdx=-1.
	avc_b_predict_motion(.l0, avc_p_partition(2, 3, 0, 0), [2]AvcMotion{}, [2]u8{}, mut
		grid)
	with_c := avc_b_predict_motion(.l1, part, [2]AvcMotion{}, [2]u8{}, mut grid)
	assert with_c[1] == a
}

fn test_cabac_b_native_residual_qp_deltas() ! {
	dir := os.getenv('NICO_AVC_CABAC_B_TESTDATA')
	if dir == '' {
		return
	}
	name := 'residual-b-qp'
	track, samples := avc_au_test_load(dir, name, 4)!
	size, full_size := 345600, 353280
	visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
	coded := os.read_bytes(os.join_path(dir, name + '-coded.yuv'))!
	unfiltered := os.read_bytes(os.join_path(dir, name + '-unfiltered.yuv'))!
	assert visible.len == 4 * size && coded.len == 4 * full_size
	assert unfiltered.len == visible.len
	mut decoder := new_avc_decoder(track)!
	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	avc_au_test_picture(mut decoder, samples[1], visible[2 * size..3 * size], coded[2 * full_size..3 * full_size])!
	before := decoder.reference or { return error('missing variable QP reference anchors') }
	b := samples[2]
	vcl := avc_sample_nal(b, 4)!
	trace := avc_b_test_native_syntax(decoder, before, vcl, 24, 2, [780, 140, 0, 0, 0, 0, 0, 0,
		0]!)!
	assert trace.map(it.position) == [165, 166, 335, 384]
	assert trace.map(it.mode) == [u8(0), 1, 0, 0]
	assert trace.map(it.qp_delta) == [-6, 7, -7, 0]
	assert trace.map(it.qp) == [18, 25, 18, 18]
	for mb in trace {
		assert mb.luma_pattern == 1 && mb.chroma_pattern == 2 && !mb.transform8x8
		assert mb.cb_ac && mb.cr_ac
	}
	mut no_b := decoder
	// Repack the first 42 EBSP bytes so length validation succeeds and
	// arithmetic decoding fails inside the first residual macroblock.
	truncated := avc_au_test_pack([vcl[..42]], 4)
	avc_au_test_decode_reject(mut decoder, Sample{ ...b, data: truncated }, 'High AVC CABAC B residual at macroblock 165: truncated or invalid codec bit field')
	avc_au_test_pixels(avc_cabac_b_picture(vcl, b, decoder.sps, decoder.pps, before, decoder.options,
		false)!.frame, coded[full_size..2 * full_size], 368)
	out := decoder.decode(b)!
	avc_au_test_pixels(out, visible[size..2 * size], 360)
	assert out.pts == b.pts && out.timescale == b.timescale
	after := decoder.reference or { return error('missing anchors after variable QP B') }
	assert after == before && decoder.b_between_references
	avc_au_test_picture(mut decoder, samples[3], visible[3 * size..], coded[3 * full_size..])!
	avc_au_test_picture(mut no_b, samples[3], visible[3 * size..], coded[3 * full_size..])!
	assert decoder.reference == no_b.reference && !decoder.b_between_references
	expected_filter := [1504, 826, 699]
	assert avc_b_test_plane_changes(visible[size..2 * size], unfiltered[size..2 * size]) == expected_filter
}

fn test_avc_b_explicit_bi_type_prefix() ! {
	mut a := avc_cabac_start(Bits{ data: [u8(0xf0), 0x80, 0] }, 16)!
	mut skip := avc_cabac_skip_contexts(.b, 0, 18)!
	mut models := avc_cabac_b_models(18)
	assert models.b_mode(mut a, mut skip, AvcCabacBState{}, AvcCabacBState{}, 0)!.mode == .bi
	assert a.bits.pos == 17
}

fn test_avc_b_implicit_weights_scale_clip_and_fallback() ! {
	assert avc_b_implicit_weights(0, 2, 6)! == AvcBWeights{43, 21}
	assert avc_b_implicit_weights(0, 4, 6)! == AvcBWeights{22, 42}
	assert avc_b_implicit_weights(6, 2, 0)! == AvcBWeights{22, 42}
	assert avc_b_implicit_weights(0, 100, 300)! == AvcBWeights{14, 50}
	assert avc_b_implicit_weights(0, 128, 512)! == AvcBWeights{0, 64}
	assert avc_b_implicit_weights(2147483600, 2147483602, 2147483606)! == AvcBWeights{43, 21}
	assert avc_b_implicit_weights(0, -3, 2)! == AvcBWeights{}
	assert avc_b_implicit_weights(0, 5, 2)! == AvcBWeights{}
	assert avc_b_implicit_weights(0, 0, 0)! == AvcBWeights{}
	if _ := avc_b_implicit_weights(-2147483648, 0, 2147483647) {
		assert false, 'accepted an out-of-range POC difference'
	} else {
		assert err.msg() == 'AVC B picture order difference exceeds signed 16-bit range'
	}
	// Signed threshold weights remain usable and clip the final sum.
	negative := avc_b_implicit_weights(0, -2, 2)!
	positive := avc_b_implicit_weights(0, 4, 2)!
	assert negative == AvcBWeights{128, -64} && negative.sample(10, 210) == 0
	assert positive == AvcBWeights{-64, 128} && positive.sample(10, 210) == 255
	assert AvcBWeights{43, 21}.sample(10, 210) == 76
	assert AvcBWeights{}.sample(10, 211) == 111
}

fn test_avc_b_deblock_uses_both_anchors_and_component_thresholds() {
	vec := AvcMotionCell{
		ready: true
	}
	under := AvcMotionCell{
		vector: AvcMotion{3, -3}
		ready:  true
	}
	at := AvcMotionCell{
		vector: AvcMotion{0, -4}
		ready:  true
	}
	picture := AvcDeblockPicture{
		luma_counts: [u8(0), 0, 0, 0, 1]
		// Four Bi cells and one L0-only cell.
		motion_cells: [vec, vec, vec, vec, vec]
		motion_l1:    [vec, under, at, AvcMotionCell{
			ready: true
			intra: true
		}, vec]
	}
	assert picture.strength(0, 1, 0, 1) == 0
	assert picture.strength(0, 1, 0, 2) == 1
	assert picture.strength(0, 1, 0, 3) == 1
	assert picture.strength(0, 1, 3, 4) == 2
}

fn avc_b_test_explicit_bi_trace(decoder AvcDecoder, anchors AvcReference, vcl []u8,
	poc int, chroma_pattern int, l0 int, l1 int) ! {
	trace := avc_b_test_native_syntax(decoder, anchors, vcl, 18, poc, [776, 143, 1, 0, 0, 0, 0,
		0, 0]!)!
	assert trace.len == 1
	mb := trace[0]
	assert mb.mode == u8(AvcCabacBMode.bi) && mb.position == 0
	assert mb.vectors[0] == AvcMotion{l0, 0} && mb.vectors[1] == AvcMotion{l1, 0}
	assert mb.luma_pattern == 15 && mb.chroma_pattern == chroma_pattern && !mb.transform8x8
	assert mb.qp == 18 && mb.qp_delta == 0
}

fn test_avc_b_native_explicit_bi_midpoint() ! {
	dir := os.getenv('NICO_AVC_CABAC_B_TESTDATA')
	if dir == '' {
		return
	}
	size, full_size := 345600, 353280
	oracle := os.read_bytes(os.join_path(dir, 'bi-unweighted.yuv'))!
	for name, idc in {
		'bi-unweighted': u32(0)
		'bi-midpoint':   u32(2)
	} {
		track, samples := avc_au_test_load(dir, name, 4)!
		visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
		coded := os.read_bytes(os.join_path(dir, name + '-coded.yuv'))!
		assert visible.len == 4 * size && coded.len == 4 * full_size
		assert visible == oracle
		mut decoder := new_avc_decoder(track)!
		assert decoder.pps.weighted_bipred == idc
		avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
		avc_au_test_picture(mut decoder, samples[1], visible[2 * size..3 * size], coded[2 * full_size..3 * full_size])!
		anchors := decoder.reference or { return error('missing midpoint Bi anchors') }
		b := samples[2]
		vcl := avc_sample_nal(b, 4)!
		avc_b_test_explicit_bi_trace(decoder, anchors, vcl, 2, 0, 1, -1)!
		avc_au_test_pixels(avc_cabac_b_picture(vcl, b, decoder.sps, decoder.pps, anchors,
			decoder.options, false)!.frame, coded[full_size..2 * full_size], 368)
		mut no_b := decoder
		out := decoder.decode(b)!
		avc_au_test_pixels(out, visible[size..2 * size], 360)
		assert out.pts == b.pts && out.timescale == b.timescale
		assert (decoder.reference or { return error('lost B anchors') }) == anchors
		avc_au_test_picture(mut decoder, samples[3], visible[3 * size..], coded[3 * full_size..])!
		avc_au_test_picture(mut no_b, samples[3], visible[3 * size..], coded[3 * full_size..])!
		assert decoder.reference == no_b.reference && !decoder.b_between_references
	}
}

fn test_avc_b_native_explicit_bi_nonmidpoint_weights() ! {
	dir := os.getenv('NICO_AVC_CABAC_B_TESTDATA')
	if dir == '' {
		return
	}
	name := 'bi-nonmidpoint'
	track, samples := avc_au_test_load(dir, name, 4)!
	size, full_size := 345600, 353280
	visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
	coded := os.read_bytes(os.join_path(dir, name + '-coded.yuv'))!
	equal := os.read_bytes(os.join_path(dir, name + '-equal.yuv'))!
	assert visible.len == 4 * size && coded.len == 4 * full_size && equal.len == visible.len
	assert equal[..size] == visible[..size] && equal[3 * size..] == visible[3 * size..]
	mut decoder := new_avc_decoder(track)!
	assert decoder.pps.weighted_bipred == 2
	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	avc_au_test_picture(mut decoder, samples[1], visible[3 * size..], coded[3 * full_size..])!
	anchors := decoder.reference or { return error('missing nonmidpoint Bi anchors') }
	assert anchors.count == 2 && anchors.pocs[0].top == 6 && anchors.pocs[1].top == 0
	for index, poc in [2, 4] {
		// Decode each non-reference B with a fresh copy of the same two anchors.
		mut weighted := decoder
		mut unweighted := AvcDecoder{
			...decoder
			pps: Pps{
				...decoder.pps
				weighted_bipred: 0
			}
		}
		b := samples[index + 2]
		vcl := avc_sample_nal(b, 4)!
		l0 := if index == 0 { 1 } else { 0 }
		l1 := if index == 0 { 0 } else { -1 }
		avc_b_test_explicit_bi_trace(decoder, anchors, vcl, poc, 2, l0, l1)!
		if index == 0 {
			mut explicit := AvcDecoder{
				...decoder
				pps: Pps{
					...decoder.pps
					weighted_bipred: 1
				}
			}
			avc_au_test_decode_reject(mut explicit, b, 'High AVC B explicit prediction weights are unsupported')
			mut distant := avc_b_test_far_anchor(decoder)!
			avc_au_test_decode_reject(mut distant, b, 'AVC B picture order difference exceeds signed 16-bit range')
		} else {
			mut padding := vcl.clone()
			assert padding.last() & 1 == 0
			padding[padding.len - 1] |= 1
			corrupt := avc_au_test_pack([padding], 4)
			avc_au_test_decode_reject(mut weighted, Sample{ ...b, data: corrupt }, 'nonzero codec alignment padding')
		}
		slot := index + 1
		want := visible[slot * size..(slot + 1) * size]
		control := equal[slot * size..(slot + 1) * size]
		avc_au_test_pixels(avc_cabac_b_picture(vcl, b, decoder.sps, decoder.pps, anchors,
			decoder.options, false)!.frame, coded[slot * full_size..(slot + 1) * full_size],
			368)
		out := weighted.decode(b)!
		avc_au_test_pixels(out, want, 360)
		assert out.pts == b.pts && out.timescale == b.timescale
		avc_au_test_pixels(unweighted.decode(b)!, control, 360)
		changes := if index == 0 { [181, 38, 34] } else { [171, 39, 41] }
		assert avc_b_test_plane_changes(want, control) == changes
		assert weighted.reference == decoder.reference && weighted.b_between_references
		avc_au_test_decode_reject(mut weighted, samples[3], 'High AVC B supports only one picture between the same anchors')
	}
}

fn test_avc_b_spatial_corner_predicates_and_list_fallback() {
	mut future := avc_motion_grid(1, 1)
	future.store_cell(AvcPartition{0, 0, 4, 4}, AvcMotionCell{ ready: true, intra: true })
	future.store(AvcPartition{12, 0, 4, 4}, AvcMotion{-1, 1})
	future.store(AvcPartition{0, 12, 4, 4}, AvcMotion{2, 0})
	future.store_cell(AvcPartition{12, 12, 4, 4}, AvcMotionCell{ ready: true, ref_idx: 1 })
	// These interior cells may meet the predicate but are not the
	// representative 4x4 cells for a direct_8x8_inference_flag=1 frame.
	future.store(AvcPartition{4, 4, 4, 4}, AvcMotion{})
	masks := avc_colocated_zero_masks(future, AvcMotionGrid{}, 1, 1)
	assert masks == [u8(2)]

	mut motion := avc_b_motion_grids(2, 1)
	part := avc_p_partition(1, 2, 0, 0)
	fallback := avc_b_spatial_prediction(part, motion)
	assert fallback.mode == .bi
	assert fallback.vectors[0] == AvcMotion{} && fallback.vectors[1] == AvcMotion{}
	motion[0].store(avc_p_partition(0, 2, 0, 0), AvcMotion{8, -4})
	pred := avc_b_spatial_prediction(part, motion)
	assert pred.mode == .l0
	for region in 0 .. 4 {
		vectors := pred.region_vectors(masks[0], region)
		want := if region == 1 { AvcMotion{} } else { AvcMotion{8, -4} }
		assert vectors[0] == want && vectors[1] == AvcMotion{}
	}
}

fn test_avc_b_native_spatial_pan_and_residual() ! {
	dir := os.getenv('NICO_AVC_CABAC_B_TESTDATA')
	if dir == '' {
		return
	}
	name := 'spatial-pan'
	size, full_size := 345600, 353280
	track, samples := avc_au_test_load(dir, name, 4)!
	visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
	coded := os.read_bytes(os.join_path(dir, name + '-coded.yuv'))!
	unfiltered := os.read_bytes(os.join_path(dir, name + '-unfiltered.yuv'))!
	assert visible.len == 4 * size && coded.len == 4 * full_size && unfiltered.len == visible.len
	// In this SPS NAL (avcC offset 8), trace_headers locates
	// frame_mbs_only_flag at bit 67. Reject field-capable sequences up front.
	mut field_config := track.config.clone()
	assert field_config[8] & 31 == 7 && field_config[16] & 0x10 != 0
	field_config[16] ^= 0x10
	if _ := new_avc_decoder(Track{ ...track, config: field_config }) {
		assert false, 'accepted a field-capable sequence'
	} else {
		assert err.msg() == 'unsupported AVC picture dimensions or interlace'
	}
	mut decoder := new_avc_decoder(track)!
	assert decoder.sps.direct_8x8 && decoder.pps.weighted_bipred == 0
	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	before_p := decoder.reference or { return error('missing spatial IDR anchor') }
	assert before_p.col_zero[0].len == 0
	p := avc_sample_nal(samples[1], 4)!
	if _ := decoder.decode(Sample{
		...samples[1]
		data: avc_au_test_pack([
			p[..p.len - 1],
		], 4)
	})
	{
		assert false, 'accepted truncated P with incomplete co-located state'
	}
	assert (decoder.reference or { return error('lost IDR anchor after rejected P') }) == before_p
	avc_au_test_picture(mut decoder, samples[1], visible[2 * size..3 * size], coded[2 * full_size..3 * full_size])!
	stored := decoder.reference or { return error('missing spatial P anchor') }
	assert stored.col_zero[0].len == 920
	b := samples[2]
	vcl := avc_sample_nal(b, 4)!
	trace := avc_b_test_native_syntax(decoder, stored, vcl, 18, 2, [1, 0, 0, 918, 1, 0, 0, 0, 0]!)!
	skips := trace.filter(it.mode == u8(AvcCabacBMode.skip))
	assert skips.len == 918 && skips.all(it.predicted_mode == .l0)
	assert skips.filter(it.vectors[0] == AvcMotion{8, 0} && it.colocated == 0).len == 798
	assert skips.filter(it.vectors[0] == AvcMotion{8, 0} && it.colocated == 15).len == 6
	direct := trace.filter(it.mode == u8(AvcCabacBMode.direct))
	assert direct.len == 1
	mb := direct[0]
	assert mb.position == 168 && mb.luma_pattern == 1 && mb.chroma_pattern == 2
	assert mb.cb_ac && mb.cr_ac && !mb.transform8x8 && mb.qp == 18 && mb.qp_delta == 0
	assert mb.predicted_mode == .l0 && mb.vectors[0] == AvcMotion{8, 0}

	mut temporal := vcl.clone()
	// trace_headers locates direct_spatial_mv_pred_flag at NAL bit 23.
	temporal[2] ^= 1
	avc_au_test_decode_reject(mut decoder, Sample{
		...b
		data: avc_au_test_pack([
			temporal,
		], 4)
	}, 'High AVC CABAC B temporal direct is unsupported at macroblock 1')
	mut without_flag := AvcDecoder{
		...decoder
		sps: Sps{
			...decoder.sps
			direct_8x8: false
		}
	}
	avc_au_test_decode_reject(mut without_flag, b, 'High AVC CABAC B direct requires 8x8 inference at macroblock 1')
	mut no_metadata := AvcDecoder{
		...decoder
		reference: AvcReference{
			...stored
			col_zero: [max_avc_cabac_references][]u8{}
		}
	}
	avc_au_test_decode_reject(mut no_metadata, b, 'High AVC CABAC B spatial direct needs validated co-located reference metadata')
	mut padding := vcl.clone()
	assert padding.last() & 1 == 0
	padding[padding.len - 1] |= 1
	avc_au_test_decode_reject(mut decoder, Sample{
		...b
		data: avc_au_test_pack([
			padding,
		], 4)
	}, 'nonzero codec alignment padding')

	avc_au_test_pixels(avc_cabac_b_picture(vcl, b, decoder.sps, decoder.pps, stored, decoder.options,
		false)!.frame, coded[full_size..2 * full_size], 368)
	mut no_b := decoder
	out := decoder.decode(b)!
	avc_au_test_pixels(out, visible[size..2 * size], 360)
	assert out.pts == b.pts && out.timescale == b.timescale
	assert decoder.reference == no_b.reference && decoder.b_between_references
	expected_filter := [0, 0, 158]
	assert avc_b_test_plane_changes(visible[size..2 * size], unfiltered[size..2 * size]) == expected_filter
	avc_au_test_picture(mut decoder, samples[3], visible[3 * size..], coded[3 * full_size..])!
	avc_au_test_picture(mut no_b, samples[3], visible[3 * size..], coded[3 * full_size..])!
	assert decoder.reference == no_b.reference && !decoder.b_between_references
	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	reset := decoder.reference or { return error('missing reset anchor') }
	assert reset.col_zero[0].len == 0
}

fn test_avc_b_native_spatial_implicit_weights() ! {
	dir := os.getenv('NICO_AVC_CABAC_B_TESTDATA')
	if dir == '' {
		return
	}
	name := 'spatial-weighted'
	size, full_size := 345600, 353280
	track, samples := avc_au_test_load(dir, name, 4)!
	visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
	coded := os.read_bytes(os.join_path(dir, name + '-coded.yuv'))!
	equal := os.read_bytes(os.join_path(dir, name + '-equal.yuv'))!
	unfiltered := os.read_bytes(os.join_path(dir, name + '-unfiltered.yuv'))!
	assert visible.len == 4 * size && coded.len == 4 * full_size
	assert equal.len == visible.len && unfiltered.len == visible.len
	assert equal[..size] == visible[..size] && equal[3 * size..] == visible[3 * size..]
	mut decoder := new_avc_decoder(track)!
	assert decoder.sps.direct_8x8 && decoder.pps.weighted_bipred == 2
	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	avc_au_test_picture(mut decoder, samples[1], visible[3 * size..], coded[3 * full_size..])!
	stored := decoder.reference or { return error('missing weighted spatial anchors') }
	assert stored.pocs[0].top == 6
	for index, poc in [2, 4] {
		mut weighted := decoder
		mut unweighted := AvcDecoder{
			...decoder
			pps: Pps{
				...decoder.pps
				weighted_bipred: 0
			}
		}
		b := samples[index + 2]
		vcl := avc_sample_nal(b, 4)!
		mut counts := [126, 129, 0, 665, 0, 0, 0, 0, 0]!
		if index == 1 {
			counts = [128, 126, 0, 666, 0, 0, 0, 0, 0]!
		}
		trace := avc_b_test_native_syntax(decoder, stored, vcl, 18, poc, counts)!
		assert trace.len == counts[3] && trace.all(it.mode == u8(AvcCabacBMode.skip))
		assert trace.filter(it.predicted_mode == .l0).len == 16
		assert trace.filter(it.predicted_mode == .l1).len == 12
		assert trace.filter(it.predicted_mode == .bi).len == 637 + index

		slot := index + 1
		want := visible[slot * size..(slot + 1) * size]
		control := equal[slot * size..(slot + 1) * size]
		avc_au_test_pixels(avc_cabac_b_picture(vcl, b, decoder.sps, decoder.pps, stored,
			decoder.options, false)!.frame, coded[slot * full_size..(slot + 1) * full_size],
			368)
		avc_au_test_pixels(weighted.decode(b)!, want, 360)
		avc_au_test_pixels(unweighted.decode(b)!, control, 360)
		want_weight := if index == 0 { [914, 209, 273] } else { [419, 292, 225] }
		want_filter := if index == 0 { [820, 282, 362] } else { [804, 306, 324] }
		assert avc_b_test_plane_changes(want, control) == want_weight
		assert avc_b_test_plane_changes(want, unfiltered[slot * size..(slot + 1) * size]) == want_filter
		assert weighted.reference == decoder.reference && weighted.b_between_references
	}
}

fn test_avc_b_native_spatial_mixed_quadrant_motion() ! {
	dir := os.getenv('NICO_AVC_CABAC_B_TESTDATA')
	if dir == '' {
		return
	}
	name := 'spatial-quadrants'
	size, full_size := 345600, 353280
	track, samples := avc_au_test_load(dir, name, 3)!
	visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
	coded := os.read_bytes(os.join_path(dir, name + '-coded.yuv'))!
	assert visible.len == 3 * size && coded.len == 3 * full_size
	mut decoder := new_avc_decoder(track)!
	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	avc_au_test_picture(mut decoder, samples[1], visible[2 * size..], coded[2 * full_size..])!
	stored := decoder.reference or { return error('missing spatial quadrant anchors') }
	b := samples[2]
	vcl := avc_sample_nal(b, 4)!
	trace := avc_b_test_native_syntax(decoder, stored, vcl, 18, 2, [1, 0, 0, 919, 0, 0, 0, 0, 0]!)!
	region_mb := trace.filter(it.position == 86)
	assert region_mb.len == 1
	assert region_mb[0].mode == u8(AvcCabacBMode.skip)
	assert region_mb[0].predicted_mode == .l0 && region_mb[0].vectors[0] == AvcMotion{8, 0}
	assert region_mb[0].colocated == 1 && stored.col_zero[0][86] == 1
	avc_au_test_pixels(avc_cabac_b_picture(vcl, b, decoder.sps, decoder.pps, stored, decoder.options,
		false)!.frame, coded[full_size..2 * full_size], 368)
	avc_au_test_pixels(decoder.decode(b)!, visible[size..2 * size], 360)
}

fn avc_b_test_type_cabac(bits int) !AvcCabac {
	return avc_cabac_start(Bits{ data: [u8(bits >> 16), u8(bits >> 8), u8(bits)] }, 16)
}

fn test_avc_b_split_cabac_binarization_and_geometry() ! {
	// Independent arithmetic vectors at QP 18, init_idc=0, no neighbours.
	// Each starts with skip=0 and selects type index+4 (Tables 9-37/41).
	payloads := [0xf00d83, 0xef368d, 0xee81ad, 0xee178d, 0xed2d12, 0xec0114, 0xeb2a69, 0xdc182a,
		0xea36b0, 0xe8e303, 0xe7c56d, 0xe78a75, 0xe5f3e2, 0xe54ff2, 0xe3e63d, 0xe29f77, 0xe0df0a,
		0xdf9e26]!
	cursors := [17, 17, 17, 17, 17, 17, 16, 15, 16, 16, 16, 16, 17, 16, 16, 16, 16, 16]!
	// List usage as a bit mask (L0=1, L1=2, Bi=3), from Table 7-14.
	first := [1, 1, 2, 2, 1, 1, 2, 2, 1, 1, 2, 2, 3, 3, 3, 3, 3, 3]!
	second := [1, 1, 2, 2, 2, 2, 1, 1, 3, 3, 3, 3, 1, 1, 2, 2, 3, 3]!
	for index, bits in payloads {
		mut a := avc_b_test_type_cabac(bits)!
		mut skip := avc_cabac_skip_contexts(.b, 0, 18)!
		mut models := avc_cabac_b_models(18)
		kind := models.b_mode(mut a, mut skip, AvcCabacBState{}, AvcCabacBState{}, 0)!
		assert kind.mode == .split && kind.code == index + 4 && a.bits.pos == cursors[index]
		parts := kind.explicit_partitions(3, 2)
		assert parts.count == 2
		w := if index % 2 == 0 { 16 } else { 8 }
		h := 128 / w
		assert parts.parts[0].geometry == AvcPartition{16, 16, w, h}
		assert parts.parts[1].geometry == AvcPartition{32 - w, 32 - h, w, h}
		assert int(parts.parts[0].mode.uses(0)) + 2 * int(parts.parts[0].mode.uses(1)) == first[index]
		assert int(parts.parts[1].mode.uses(0)) + 2 * int(parts.parts[1].mode.uses(1)) == second[index]
	}
}

fn avc_b_test_l1_bi_parts(mb AvcBTestMacroblock, code int, pos int, cbp int, l0_mv int, l1_mv int) {
	assert mb.mode == u8(AvcCabacBMode.split) && mb.mb_type == code && mb.position == pos
	assert mb.luma_pattern + 16 * mb.chroma_pattern == cbp
	assert mb.qp == 18 && mb.qp_delta == 0 && !mb.transform8x8
	assert mb.predicted_mode == .l1 && mb.predictions[1].mode == .bi
	assert mb.vectors[0] == AvcMotion{} && mb.vectors[1] == AvcMotion{}
	assert mb.predictions[1].vectors[0] == AvcMotion{l0_mv, 0}
	assert mb.predictions[1].vectors[1] == AvcMotion{l1_mv, 0}
}

fn test_avc_b_native_split_l1_bi_and_follow_on_reference() ! {
	dir := os.getenv('NICO_AVC_CABAC_B_TESTDATA')
	if dir == '' {
		return
	}
	name := 'split-unweighted'
	size, full_size := 345600, 353280
	track, samples := avc_au_test_load(dir, name, 4)!
	visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
	coded := os.read_bytes(os.join_path(dir, name + '-coded.yuv'))!
	unfiltered := os.read_bytes(os.join_path(dir, name + '-unfiltered.yuv'))!
	assert visible.len == 4 * size && coded.len == 4 * full_size && unfiltered.len == visible.len
	mut decoder := new_avc_decoder(track)!
	assert decoder.pps.weighted_bipred == 0 && decoder.pps.transform8x8
	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	avc_au_test_picture(mut decoder, samples[1], visible[2 * size..3 * size], coded[2 * full_size..3 * full_size])!
	anchors := decoder.reference or { return error('missing split anchors') }
	b := samples[2]
	vcl := avc_sample_nal(b, 4)!
	trace := avc_b_test_native_syntax(decoder, anchors, vcl, 18, 2, [774, 144, 0, 0, 0, 2, 0, 0,
		0]!)!
	assert trace.len == 2
	avc_b_test_l1_bi_parts(trace[0], 15, 1, 42, 3, -1)
	avc_b_test_l1_bi_parts(trace[1], 14, 40, 4, 1, 0)
	mut padding := vcl.clone()
	assert padding.last() & 1 == 0
	padding[padding.len - 1] |= 1
	avc_au_test_decode_reject(mut decoder, Sample{
		...b
		data: avc_au_test_pack([
			padding,
		], 4)
	}, 'nonzero codec alignment padding')
	mut no_b := decoder
	avc_au_test_pixels(avc_cabac_b_picture(vcl, b, decoder.sps, decoder.pps, anchors,
		decoder.options, false)!.frame, coded[full_size..2 * full_size], 368)
	out := decoder.decode(b)!
	avc_au_test_pixels(out, visible[size..2 * size], 360)
	assert out.pts == b.pts && out.timescale == b.timescale
	assert decoder.reference == no_b.reference && decoder.b_between_references
	want_filter := [842, 268, 358]
	assert avc_b_test_plane_changes(visible[size..2 * size], unfiltered[size..2 * size]) == want_filter
	avc_au_test_picture(mut decoder, samples[3], visible[3 * size..], coded[3 * full_size..])!
	avc_au_test_picture(mut no_b, samples[3], visible[3 * size..], coded[3 * full_size..])!
	assert decoder.reference == no_b.reference && !decoder.b_between_references
}

fn test_avc_b_native_split_implicit_weights() ! {
	dir := os.getenv('NICO_AVC_CABAC_B_TESTDATA')
	if dir == '' {
		return
	}
	name := 'split-weighted'
	size, full_size := 345600, 353280
	track, samples := avc_au_test_load(dir, name, 4)!
	visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
	coded := os.read_bytes(os.join_path(dir, name + '-coded.yuv'))!
	equal := os.read_bytes(os.join_path(dir, name + '-equal.yuv'))!
	unfiltered := os.read_bytes(os.join_path(dir, name + '-unfiltered.yuv'))!
	assert visible.len == 4 * size && coded.len == 4 * full_size
	assert equal.len == visible.len && unfiltered.len == visible.len
	assert equal[..size] == visible[..size] && equal[3 * size..] == visible[3 * size..]
	mut decoder := new_avc_decoder(track)!
	assert decoder.pps.weighted_bipred == 2 && decoder.pps.transform8x8
	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	avc_au_test_picture(mut decoder, samples[1], visible[3 * size..], coded[3 * full_size..])!
	anchors := decoder.reference or { return error('missing weighted split anchors') }
	assert anchors.pocs[0].top == 6
	for index, poc in [2, 4] {
		b := samples[index + 2]
		vcl := avc_sample_nal(b, 4)!
		trace := avc_b_test_native_syntax(decoder, anchors, vcl, 18, poc, [775, 144, 0, 0, 0, 1,
			0, 0, 0]!)!
		assert trace.len == 1
		avc_b_test_l1_bi_parts(trace[0], 15, 3, 42, 1, -1)
		slot := index + 1
		want := visible[slot * size..(slot + 1) * size]
		control := equal[slot * size..(slot + 1) * size]
		avc_au_test_pixels(avc_cabac_b_picture(vcl, b, decoder.sps, decoder.pps, anchors,
			decoder.options, false)!.frame, coded[slot * full_size..(slot + 1) * full_size],
			368)
		mut weighted := decoder
		mut unweighted := AvcDecoder{
			...decoder
			pps: Pps{
				...decoder.pps
				weighted_bipred: 0
			}
		}
		avc_au_test_pixels(weighted.decode(b)!, want, 360)
		avc_au_test_pixels(unweighted.decode(b)!, control, 360)
		want_weight := if index == 0 { [81, 13, 12] } else { [80, 14, 11] }
		want_filter := if index == 0 { [852, 270, 362] } else { [850, 270, 366] }
		assert avc_b_test_plane_changes(want, control) == want_weight
		assert avc_b_test_plane_changes(want, unfiltered[slot * size..(slot + 1) * size]) == want_filter
		assert weighted.reference == decoder.reference && weighted.b_between_references
	}
}

fn test_avc_b_split_internal_seam_uses_mixed_reference_sets() {
	// Type 15 uses one anchor on the left and both on the right, even
	// when their vectors are identical. Luma coefficients take precedence.
	parts := AvcCabacBType{.split, 15}.explicit_partitions(0, 1)
	mut motion := avc_b_motion_grids(1, 1)
	for i in 0 .. parts.count {
		part := parts.parts[i]
		avc_b_store_motion(part.mode, part.geometry, [2]AvcMotion{}, [2]u8{}, mut motion)
	}
	mut counts := []u8{len: 16}
	counts[5] = 1
	picture := AvcDeblockPicture{
		luma_counts:  counts
		motion_cells: motion[0].cells
		motion_l1:    motion[1].cells
	}
	assert picture.strength(0, 0, 0, 1) == 0
	assert picture.strength(0, 0, 1, 2) == 1
	assert picture.strength(0, 0, 5, 6) == 2
}

fn test_avc_b_subtype_cabac_binarization_and_size_gate() ! {
	// Independent arithmetic vectors starting at sub_mb_type, QP=18.
	payloads := [0xc80000, 0x8d8000, 0xb44000, 0, 0x2b8000, 0x3e4000, 0x536000, 0x608000, 0x6f2000,
		0x75a000, 0x7be000, 0x7f0000, 0x880800]!
	cursors := [11, 11, 12, 11, 12, 12, 13, 13, 14, 14, 15, 13, 14]!
	for subtype, bits in payloads {
		mut a := avc_b_test_type_cabac(bits)!
		mut models := avc_cabac_b_models(18)
		actual := models.b_subtype(mut a)!
		assert actual == subtype, 'expected subtype ${subtype}, got ${actual}'
		assert a.bits.pos == cursors[subtype], 'bit cursor for subtype ${subtype}'
		if subtype > 3 {
			a = avc_b_test_type_cabac(bits)!
			models = avc_cabac_b_models(18)
			if _ := models.b_partitions(mut a, AvcCabacBType{.sub8, 22}, 6, 40) {
				assert false, 'accepted a B subdivision smaller than 8x8'
			} else {
				assert err.msg() == 'High AVC CABAC B_8x8 subtype ${subtype} is unsupported at macroblock 6 region 0'
			}
			assert a.bits.pos == cursors[subtype]
		}
	}
}

fn test_avc_b_sub8_spatial_prediction_uses_macroblock_neighbors() {
	mut parts := [4]AvcBPartition{}
	parts[0] = AvcBPartition{avc_p_subpartition(0, 2, 0, 8, 8, 0), .l0}
	parts[1] = AvcBPartition{avc_p_subpartition(0, 2, 1, 8, 8, 0), .direct}
	mut mvds := [4][2]AvcMotion{}
	mvds[0][0] = AvcMotion{12, 0}
	mut motion := avc_b_motion_grids(2, 1)
	got := avc_b_partition_predictions(AvcBPartitions{parts, 2, true}, 0, 2, 0, AvcBPartDeltas{
		vectors: mvds
	}, mut motion)
	assert got[0].mode == .l0 && got[0].vectors[0] == AvcMotion{12, 0}
	assert got[1].mode == .bi
	assert got[1].vectors[0] == AvcMotion{} && got[1].vectors[1] == AvcMotion{}

	// A reconstructed direct sibling is available to a later explicit
	// sibling's MV predictor even though it never contributed a coded MVD.
	motion = avc_b_motion_grids(2, 1)
	motion[0].store(avc_p_partition(0, 2, 0, 0), AvcMotion{12, -4})
	parts[0] = AvcBPartition{avc_p_subpartition(1, 2, 0, 8, 8, 0), .direct}
	parts[1] = AvcBPartition{avc_p_subpartition(1, 2, 1, 8, 8, 0), .l0}
	later := avc_b_partition_predictions(AvcBPartitions{parts, 2, true}, 1, 2, 0, AvcBPartDeltas{}, mut
		motion)
	assert later[0].mode == .l0 && later[0].vectors[0] == AvcMotion{12, -4}
	assert later[1].mode == .l0 && later[1].vectors[0] == AvcMotion{12, -4}
}

fn avc_b_test_sub8_layout(mb AvcBTestMacroblock, pos int, expected [4]AvcCabacBMode) {
	assert mb.mb_type == 22 && mb.mode == u8(AvcCabacBMode.sub8) && mb.position == pos
	assert mb.partitions.count == 4 && mb.qp == 18 && mb.qp_delta == 0
	for region in 0 .. 4 {
		assert mb.partitions.parts[region].mode == expected[region]
		assert mb.partitions.parts[region].geometry == avc_p_subpartition(pos, 40, region,
			8, 8, 0)
	}
}

fn test_avc_b_native_sub8_explicit_4x4_and_8x8_transforms() ! {
	dir := os.getenv('NICO_AVC_CABAC_B_TESTDATA')
	if dir == '' {
		return
	}
	size, full_size := 345600, 353280
	for name, transform8x8 in {
		'sub8-explicit-4x4': false
		'sub8-explicit-8x8': true
	} {
		track, samples := avc_au_test_load(dir, name, 3)!
		visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
		coded := os.read_bytes(os.join_path(dir, name + '-coded.yuv'))!
		assert visible.len == 3 * size && coded.len == 3 * full_size
		mut decoder := new_avc_decoder(track)!
		assert decoder.pps.transform8x8
		avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
		avc_au_test_picture(mut decoder, samples[1], visible[2 * size..], coded[2 * full_size..])!
		anchors := decoder.reference or { return error('missing explicit B_8x8 anchors') }
		b := samples[2]
		vcl := avc_sample_nal(b, 4)!
		trace := avc_b_test_native_syntax(decoder, anchors, vcl, 18, 2, [775, 144, 0, 0, 0, 0,
			1, 0, 0]!)!
		assert trace.len == 1
		mb := trace[0]
		avc_b_test_sub8_layout(mb, if transform8x8 { 3 } else { 1 }, [
			AvcCabacBMode.l0,
			.l1,
			.l1,
			.bi,
		]!)
		assert mb.luma_pattern == 8 && mb.transform8x8 == transform8x8
		assert mb.chroma_pattern == if transform8x8 {
			0
		} else {
			2
		}
		assert mb.predictions[3].vectors[0] == AvcMotion{if transform8x8 { 1 } else { 3 }, 0}
		assert mb.predictions[3].vectors[1] == AvcMotion{-1, 0}
		avc_au_test_pixels(avc_cabac_b_picture(vcl, b, decoder.sps, decoder.pps, anchors,
			decoder.options, false)!.frame, coded[full_size..2 * full_size], 368)
		avc_au_test_pixels(decoder.decode(b)!, visible[size..2 * size], 360)

		// Only a direct subtype needs the direct-inference gate.
		mut explicit_only := AvcDecoder{
			...decoder
			reference:            AvcReference{
				...anchors
				col_zero: [max_avc_cabac_references][]u8{}
			}
			sps:                  Sps{
				...decoder.sps
				direct_8x8: false
			}
			b_between_references: false
		}
		avc_au_test_pixels(explicit_only.decode(b)!, visible[size..2 * size], 360)
	}
}

fn test_avc_b_native_sub8_mixed_spatial_direct() ! {
	dir := os.getenv('NICO_AVC_CABAC_B_TESTDATA')
	if dir == '' {
		return
	}
	name := 'sub8-spatial'
	size, full_size := 345600, 353280
	track, samples := avc_au_test_load(dir, name, 4)!
	visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
	coded := os.read_bytes(os.join_path(dir, name + '-coded.yuv'))!
	unfiltered := os.read_bytes(os.join_path(dir, name + '-unfiltered.yuv'))!
	assert visible.len == 4 * size && coded.len == 4 * full_size && unfiltered.len == visible.len
	mut decoder := new_avc_decoder(track)!
	assert decoder.sps.direct_8x8
	avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
	avc_au_test_picture(mut decoder, samples[1], visible[2 * size..3 * size], coded[2 * full_size..3 * full_size])!
	anchors := decoder.reference or { return error('missing mixed B_8x8 anchors') }
	b := samples[2]
	vcl := avc_sample_nal(b, 4)!
	trace := avc_b_test_native_syntax(decoder, anchors, vcl, 18, 2, [126, 126, 0, 666, 0, 0, 2,
		0, 0]!)!
	sub8 := trace.filter(it.mb_type == 22)
	assert sub8.len == 2
	first := sub8[0]
	second := sub8[1]
	avc_b_test_sub8_layout(first, 0, [AvcCabacBMode.l0, .l1, .l1, .direct]!)
	assert first.luma_pattern == 0 && first.chroma_pattern == 0
	assert first.predictions[3].mode == .bi
	assert first.predictions[3].vectors[0] == AvcMotion{}
		&& first.predictions[3].vectors[1] == AvcMotion{}
	avc_b_test_sub8_layout(second, 1, [AvcCabacBMode.l0, .direct, .direct, .bi]!)
	assert second.luma_pattern == 8 && second.chroma_pattern == 2 && !second.transform8x8
	assert second.predictions[1].mode == .l1 && second.predictions[2].mode == .l1
	assert second.predictions[1].vectors[1] == AvcMotion{}
		&& second.predictions[2].vectors[1] == AvcMotion{}
	assert second.predictions[3].vectors[0] == AvcMotion{3, 0}
	assert second.predictions[3].vectors[1] == AvcMotion{-1, 0}

	mut temporal := vcl.clone()
	temporal[2] ^= 1 // direct_spatial_mv_pred_flag is NAL bit 23.
	bad_temporal := avc_au_test_pack([temporal], 4)
	avc_au_test_decode_reject(mut decoder, Sample{ ...b, data: bad_temporal }, 'High AVC CABAC B temporal direct is unsupported at macroblock 0')
	mut without_flag := AvcDecoder{
		...decoder
		sps: Sps{
			...decoder.sps
			direct_8x8: false
		}
	}
	avc_au_test_decode_reject(mut without_flag, b, 'High AVC CABAC B direct requires 8x8 inference at macroblock 0')
	mut padding := vcl.clone()
	assert padding.last() & 1 == 0
	padding[padding.len - 1] |= 1
	bad_padding := avc_au_test_pack([padding], 4)
	avc_au_test_decode_reject(mut decoder, Sample{ ...b, data: bad_padding }, 'nonzero codec alignment padding')

	avc_au_test_pixels(avc_cabac_b_picture(vcl, b, decoder.sps, decoder.pps, anchors,
		decoder.options, false)!.frame, coded[full_size..2 * full_size], 368)
	mut no_b := decoder
	out := decoder.decode(b)!
	avc_au_test_pixels(out, visible[size..2 * size], 360)
	assert out.pts == b.pts && out.timescale == b.timescale
	assert decoder.reference == no_b.reference && decoder.b_between_references
	want_filter := [800, 304, 318]
	assert avc_b_test_plane_changes(visible[size..2 * size], unfiltered[size..2 * size]) == want_filter
	avc_au_test_picture(mut decoder, samples[3], visible[3 * size..], coded[3 * full_size..])!
	avc_au_test_picture(mut no_b, samples[3], visible[3 * size..], coded[3 * full_size..])!
	assert decoder.reference == no_b.reference && !decoder.b_between_references
}

fn test_avc_b_intra_right_above_is_available_with_no_reference() {
	mut motion := avc_b_motion_grids(3, 2)
	intra := avc_p_partition(2, 3, 0, 0)
	current := avc_p_partition(4, 3, 0, 0)
	// The upper-left fallback has a reference and a nonzero vector in both lists.
	for list in 0 .. 2 {
		motion[list].store(avc_p_partition(0, 3, 0, 0), AvcMotion{11, -3})
		_, _, before := motion[list].neighbors(current)
		assert before.has_ref(0) && before.vector == AvcMotion{11, -3}
	}
	avc_b_store_motion(.intra_nxn, intra, [2]AvcMotion{}, [2]u8{}, mut motion)
	for list in 0 .. 2 {
		_, _, above_right := motion[list].neighbors(current)
		assert above_right.ready && !above_right.has_ref(0)
		assert above_right.vector == AvcMotion{}
	}
}

fn test_avc_b_native_intra_and_following_reference() ! {
	dir := os.getenv('NICO_AVC_CABAC_B_TESTDATA')
	if dir == '' {
		return
	}
	size, full_size := 345600, 353280
	for name, use_i16 in {
		'intra-nxn': false
		'intra-i16': true
	} {
		track, samples := avc_au_test_load(dir, name, 4)!
		visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
		coded := os.read_bytes(os.join_path(dir, name + '-coded.yuv'))!
		unfiltered := os.read_bytes(os.join_path(dir, name + '-unfiltered.yuv'))!
		assert visible.len == 4 * size && coded.len == 4 * full_size
		assert unfiltered.len == visible.len
		mut decoder := new_avc_decoder(track)!
		avc_au_test_picture(mut decoder, samples[0], visible[..size], coded[..full_size])!
		avc_au_test_picture(mut decoder, samples[1], visible[2 * size..3 * size], coded[2 * full_size..3 * full_size])!
		anchors := decoder.reference or { return error('missing B intra anchors') }
		mut no_b := decoder
		b := samples[2]
		vcl := avc_sample_nal(b, 4)!
		counts := if use_i16 { [775, 144, 0, 0, 0, 0, 0, 0, 1]! } else { [775, 143, 0, 0, 0, 0,
				0, 2, 0]! }
		trace := avc_b_test_native_syntax(decoder, anchors, vcl, 18, 2, counts)!
		intra := trace.filter(it.mode in [u8(AvcCabacBMode.intra_nxn), u8(AvcCabacBMode.intra_i16)])
		assert intra.len == if use_i16 {
			1
		} else {
			2
		}
		first := intra[0]
		assert first.position == 1 && first.qp == 18 && first.qp_delta == 0
		assert first.luma_pattern == 15 && first.chroma_pattern == 2 && !first.transform8x8
		assert first.cb_ac && first.cr_ac
		assert first.mb_type == if use_i16 {
			24
		} else {
			23
		} // I16 prefix before its suffix.
		if !use_i16 {
			eight := intra[1]
			assert eight.position == 86 && eight.qp == 18 && eight.qp_delta == 0
			assert eight.luma_pattern == 15 && eight.chroma_pattern == 1 && eight.transform8x8
		}

		mut constrained := AvcDecoder{
			...decoder
			pps: Pps{
				...decoder.pps
				constrained_intra: true
			}
		}
		avc_au_test_decode_reject(mut constrained, b, 'High AVC CABAC constrained intra prediction in B is unsupported at macroblock 1')
		truncated := avc_au_test_pack([vcl[..vcl.len - 1]], 4)
		avc_au_test_decode_reject(mut decoder, Sample{ ...b, data: truncated }, 'truncated or invalid codec bit field')

		avc_au_test_pixels(avc_cabac_b_picture(vcl, b, decoder.sps, decoder.pps, anchors,
			decoder.options, false)!.frame, coded[full_size..2 * full_size], 368)
		original := b.data.clone()
		got := decoder.decode(b)!
		assert b.data == original && got.pts == b.pts && got.timescale == b.timescale
		avc_au_test_pixels(got, visible[size..2 * size], 360)
		assert decoder.reference == no_b.reference && decoder.b_between_references
		want_filter := if use_i16 { [845, 268, 362] } else { [825, 264, 359] }
		assert avc_b_test_plane_changes(visible[size..2 * size], unfiltered[size..2 * size]) == want_filter

		avc_au_test_picture(mut decoder, samples[3], visible[3 * size..], coded[3 * full_size..])!
		avc_au_test_picture(mut no_b, samples[3], visible[3 * size..], coded[3 * full_size..])!
		assert decoder.reference == no_b.reference && !decoder.b_between_references
	}
}

fn avc_au_multislice_times(dir string, name string, track Track, samples []Sample) ![]i64 {
	pts := os.read_lines(os.join_path(dir, name + '.pts'))!
	packets := os.read_lines(os.join_path(dir, name + '.packets'))!
	assert pts.len == samples.len + 1 && pts[0].u32() == track.timescale
	assert packets.len == samples.len
	for i, sample in samples {
		times := packets[i].split(' ')
		assert times.len == 2 && times[0].i64() == sample.dts && times[1].i64() == sample.pts
	}
	mut ordered := samples.map(it.pts)
	ordered.sort()
	assert ordered == pts[1..].map(it.i64())
	return ordered
}

fn test_avc_au_native_two_slice_idr_and_strict_single_slice_control() ! {
	dir := os.getenv('NICO_AVC_CABAC_MULTISLICE_TESTDATA')
	if dir == '' {
		return
	}
	visible_size, coded_size := 345600, 353280
	for name, accepted in {
		'single_idr': [0, 1, 3, 6]
		'two_idr':    [1, 3]
	} {
		track, samples := avc_au_test_load(dir, name, 8)!
		order := avc_au_multislice_times(dir, name, track, samples)!
		visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
		coded := os.read_bytes(os.join_path(dir, name + '_coded.yuv'))!
		assert visible.len == samples.len * visible_size && coded.len == samples.len * coded_size
		mut decoder := new_avc_decoder_with_options(track, AvcDecoderOptions{
			allow_cabac_360p_two_slice_idr: name == 'two_idr'
		})!
		mut default_decoder := new_avc_decoder(track)!
		mut compatible := new_avc_decoder_with_options(track, AvcDecoderOptions{
			allow_cabac_360p_two_slice_idr:       true
			allow_x264_cabac_final_alignment_bit: true
			allow_dense_cabac_idr:                true
		})!
		for i, sample in samples {
			assert sample.sync && order[i] == sample.pts
			expected := visible[i * visible_size..(i + 1) * visible_size]
			full := coded[i * coded_size..(i + 1) * coded_size]
			if i in accepted {
				avc_au_test_picture(mut decoder, sample, expected, full)!
			} else {
				avc_au_test_decode_reject(mut decoder, sample, 'nonzero codec alignment padding')
				if name == 'two_idr' {
					avc_au_test_decode_reject(mut compatible, sample, 'nonzero codec alignment padding')
				}
			}
			if name == 'two_idr' {
				avc_au_test_decode_reject(mut default_decoder, sample, 'AVC access unit allows only filler after its single slice NAL')
				if i in accepted {
					avc_au_test_picture(mut compatible, sample, expected, full)!
				}
			}
		}
	}
	track, samples := avc_au_test_load(dir, 'two_ipb', 8)!
	order := avc_au_multislice_times(dir, 'two_ipb', track, samples)!
	assert order != samples.map(it.pts)
	mut decoder := new_avc_decoder_with_options(track, AvcDecoderOptions{
		allow_cabac_360p_two_slice_idr: true
	})!
	avc_au_test_decode_reject(mut decoder, samples[0], 'AVC two-slice IDR requires short-term marking and matching deblocking idc 1 or 2')
	for sample in samples[1..] {
		avc_au_test_decode_reject(mut decoder, sample, 'AVC access unit allows only filler after its single slice NAL')
	}
}

// Change the initial 17-bit Exp-Golomb code without touching later header
// bits, byte alignment or entropy data. The modified code has no EPB.
fn avc_au_test_change_slice_start(nal []u8, start u32) []u8 {
	assert start >= 255 && start <= 510
	assert nal[1] == 0 && nal[2] == 0xf0 && nal[3] & 0x80 != 0 // ue(480).
	mut edited := nal.clone()
	code := start + 1
	edited[2] = u8(code >> 1)
	edited[3] = (edited[3] & 0x7f) | u8((code & 1) << 7)
	return edited
}

fn test_avc_au_two_slice_idr_rejects_incomplete_pictures_and_preserves_old_reference() ! {
	dir := os.getenv('NICO_AVC_CABAC_MULTISLICE_TESTDATA')
	if dir == '' {
		return
	}
	track, originals := avc_au_test_load(dir, 'single_ip', 8)!
	dual_track, dual := avc_au_test_load(dir, 'two_idr', 8)!
	options := AvcDecoderOptions{
		allow_cabac_360p_two_slice_idr: true
	}
	assert track.config == dual_track.config
	mut decoder := new_avc_decoder_with_options(track, options)!
	mut pristine := new_avc_decoder_with_options(track, options)!
	assert decoder.decode(originals[0])! == pristine.decode(originals[0])!
	replacement := dual[1]
	slices := avc_sample_slices(replacement, decoder.length_size, true)!
	different := avc_sample_slices(dual[0], decoder.length_size, true)!
	for second, failure in {
		'duplicate': 'AVC second IDR slice must start at an interior macroblock row'
		'mid_row':   'AVC second IDR slice must start at an interior macroblock row'
		'overlap':   'High AVC CABAC slice end does not match picture geometry'
		'identity':  'AVC two-slice IDR headers disagree on picture identity'
		'truncated': 'truncated or invalid codec bit field'
	} {
		tail := match second {
			'duplicate' { slices.first }
			'mid_row' { avc_au_test_change_slice_start(slices.second, 481) }
			'overlap' { avc_au_test_change_slice_start(slices.second, 440) }
			'identity' { different.second }
			else { slices.second[..slices.second.len - 8] }
		}
		data := avc_au_test_pack([slices.first, tail], decoder.length_size)
		avc_au_test_decode_reject(mut decoder, Sample{ ...replacement, data: data }, failure)
	}
	for nals in [[slices.first, slices.second, slices.second],
		[slices.first, [u8(0x0c), 0x80], slices.second]] {
		data := avc_au_test_pack(nals, decoder.length_size)
		avc_au_test_decode_reject(mut decoder, Sample{ ...replacement, data: data }, 'AVC access unit allows only filler after its single slice NAL')
	}
	mut many := [slices.first, slices.second]
	for _ in 0 .. max_avc_access_unit_nals - 1 {
		many << [u8(0x0c), 0x80]
	}
	for data, failure in {
		'count': 'AVC access unit exceeds the NAL count limit'
		'size':  'AVC sample exceeds size limit'
	} {
		excess := if data == 'count' {
			avc_au_test_pack(many, decoder.length_size)
		} else {
			[]u8{len: max_avc_sample + 1}
		}
		avc_au_test_decode_reject(mut decoder, Sample{ ...replacement, data: excess },
			failure)
	}
	avc_au_test_decode_reject(mut decoder, Sample{ ...replacement, sync: false }, 'AVC IDR needs a sync sample')
	// The unchanged native P sample must still consume the old IDR reference.
	visible := os.read_bytes(os.join_path(dir, 'single_ip.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'single_ip_coded.yuv'))!
	avc_au_test_picture(mut decoder, originals[1], visible[345600..691200], coded[353280..706560])!
	pristine.decode(originals[1])!
	assert decoder.reference == pristine.reference
	visible_dual := os.read_bytes(os.join_path(dir, 'two_idr.yuv'))!
	coded_dual := os.read_bytes(os.join_path(dir, 'two_idr_coded.yuv'))!
	avc_au_test_picture(mut decoder, replacement, visible_dual[345600..691200], coded_dual[353280..706560])!
}

fn test_avc_au_two_slice_engines_share_one_picture_budget() ! {
	dir := os.getenv('NICO_AVC_CABAC_MULTISLICE_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'two_idr', 8)!
	decoder := new_avc_decoder(track)!
	sample := samples[1]
	slices := avc_sample_slices(sample, decoder.length_size, true)!
	mut first_bits := avc_cabac_vcl_reader(slices.first)!
	mut second_bits := avc_cabac_vcl_reader(slices.second)!
	first := avc_slice_header(mut first_bits, decoder.sps, decoder.pps)!
	second := avc_idr_slice_header(mut second_bits, decoder.sps, decoder.pps, true)!
	width := decoder.sps.mb_width
	top_rows := int(second.first_mb) / width
	bottom_rows := decoder.sps.mb_height - top_rows
	// Count VCL bytes once and apply the picture MB term once.
	budget := 32 * (slices.first.len + slices.second.len) / 3 + 96 * 920
	mut a := avc_cabac_start(first_bits, budget)!
	avc_cabac_idr_rows(mut a, sample, width, top_rows, decoder.pps, first)!
	mut b := avc_cabac_start(second_bits, a.bins_left)!
	avc_cabac_idr_rows(mut b, sample, width, bottom_rows, decoder.pps, second)!
	used := budget - b.bins_left
	assert used > 0 && used <= budget

	// With one fewer bin than both slices actually use, the first still
	// completes and the second runs out even though its arithmetic is fresh.
	mut limited_a := avc_cabac_start(first_bits, used - 1)!
	avc_cabac_idr_rows(mut limited_a, sample, width, top_rows, decoder.pps, first)!
	mut limited_b := avc_cabac_start(second_bits, limited_a.bins_left)!
	if _ := avc_cabac_idr_rows(mut limited_b, sample, width, bottom_rows, decoder.pps,
		second)
	{
		assert false, 'the second slice exceeded the shared picture budget'
	} else {
		assert err.msg() == 'AVC CABAC bin budget exhausted'
	}
}

fn test_avc_au_native_two_slice_idr_then_single_slice_p_uses_committed_reference() ! {
	dir := os.getenv('NICO_AVC_CABAC_MULTISLICE_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_au_test_load(dir, 'reference_chain', 4)!
	assert avc_au_multislice_times(dir, 'reference_chain', track, samples)! == samples.map(it.pts)
	assert samples.map(it.sync) == [true, true, false, false]
	visible := os.read_bytes(os.join_path(dir, 'reference_chain.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'reference_chain_coded.yuv'))!
	visible_size, coded_size := 345600, 353280
	assert visible.len == samples.len * visible_size && coded.len == samples.len * coded_size
	options := AvcDecoderOptions{
		allow_cabac_360p_two_slice_idr: true
	}
	mut decoder := new_avc_decoder_with_options(track, options)!
	slices := avc_sample_slices(samples[1], decoder.length_size, true)!
	for i, sample in samples {
		if i == 1 {
			// Seeing just the first slice cannot install a partial reference.
			avc_au_test_decode_reject(mut decoder, Sample{
				...sample
				data: avc_au_test_pack([slices.first], decoder.length_size)
			}, 'High AVC CABAC slice end does not match picture geometry')
		}
		avc_au_test_picture(mut decoder, sample, visible[i * visible_size..(i + 1) * visible_size],
			coded[i * coded_size..(i + 1) * coded_size])!
		reference := decoder.reference or {
			return error('missing reference in native I/I/P/P chain')
		}

		assert reference.count == 1
		assert reference.frame_nums[0] == [u32(0), 0, 1, 2][i]
		assert reference.next_frame == reference.frame_nums[0] + 1
		assert reference.frames[0].pts == sample.pts
	}

	// Decode the exact same P with the old IDR still installed. Its reference
	// number is legal, so different pixels show which coded picture it used.
	mut stale := new_avc_decoder_with_options(track, options)!
	stale.decode(samples[0])!
	p := samples[2]
	wrong := stale.decode(p)!
	assert wrong.pts == p.pts
	luma_size := 640 * 360
	split := 640 * 192 // Row 12 of the 16-sample macroblock grid.
	expected_y := visible[2 * visible_size..2 * visible_size + luma_size]
	assert wrong.y[..split] != expected_y[..split]
	assert wrong.y[split..] != expected_y[split..]
}

fn test_avc_au_native_two_slice_idr_deblock_uses_only_band_edges() ! {
	dir := os.getenv('NICO_AVC_CABAC_MULTISLICE_TESTDATA')
	if dir == '' {
		return
	}
	band_name := 'two_idr_filter_band'
	cross_name := 'two_idr_filter_cross'
	track, samples := avc_au_test_load(dir, band_name, 8)!
	cross_track, cross_samples := avc_au_test_load(dir, cross_name, 8)!
	order := avc_au_multislice_times(dir, band_name, track, samples)!
	assert avc_au_multislice_times(dir, cross_name, cross_track, cross_samples)! == order

	visible := os.read_bytes(os.join_path(dir, band_name + '.yuv'))!
	coded := os.read_bytes(os.join_path(dir, band_name + '_coded.yuv'))!
	unfiltered := os.read_bytes(os.join_path(dir, band_name + '_unfiltered_coded.yuv'))!
	crossed := os.read_bytes(os.join_path(dir, cross_name + '_coded.yuv'))!
	visible_size, coded_size := 345600, 353280
	assert visible.len == samples.len * visible_size
	assert coded.len == samples.len * coded_size && unfiltered.len == coded.len
	assert crossed.len == coded.len

	probe := AvcDecoderOptions{
		allow_cabac_360p_two_slice_idr: true
	}
	mut decoder := new_avc_decoder_with_options(track, probe)!
	mut cross_decoder := new_avc_decoder_with_options(cross_track, probe)!
	mut default_decoder := new_avc_decoder(track)!
	mut compatible := new_avc_decoder_with_options(track, AvcDecoderOptions{
		...probe
		allow_x264_cabac_final_alignment_bit: true
	})!
	avc_au_test_decode_reject(mut compatible, samples[0], 'nonzero codec alignment padding')

	for i, sample in samples {
		assert sample.sync && cross_samples[i].sync && sample.pts == order[i]
		avc_au_test_decode_reject(mut default_decoder, sample, 'AVC access unit allows only filler after its single slice NAL')
		avc_au_test_decode_reject(mut cross_decoder, cross_samples[i], 'AVC two-slice IDR requires short-term marking and matching deblocking idc 1 or 2')
		if i !in [1, 3] {
			avc_au_test_decode_reject(mut decoder, sample, 'nonzero codec alignment padding')
			continue
		}
		start := i * coded_size
		full := coded[start..start + coded_size]
		raw := unfiltered[start..start + coded_size]
		cross := crossed[start..start + coded_size]
		avc_au_test_picture(mut decoder, sample, visible[i * visible_size..(i + 1) * visible_size],
			full)!

		// All three planes have filtering changes in both bands.
		y := 640 * 368
		c := y / 4
		for offsets in [[0, 640 * 192, y]!, [y, y + 320 * 96, y + c]!,
			[y + c, y + c + 320 * 96, coded_size]!] {
			top, seam, end := offsets[0], offsets[1], offsets[2]
			assert full[top..seam] != raw[top..seam]
			assert full[seam..end] != raw[seam..end]
		}

		// The two native encodes have identical unfiltered coded pixels.
		// At x=0 a cross-band filter would change both sides of the seam.
		for edge in [640 * 191, 640 * 192] {
			assert full[edge] == raw[edge] && cross[edge] != full[edge]
		}
	}
}
