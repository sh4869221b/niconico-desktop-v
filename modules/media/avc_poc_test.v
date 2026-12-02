module media

import encoding.binary
import os

fn test_avc_poc0_half_range_ties_and_width() ! {
	idr := AvcPoc0Syntax{2, -2}.derive(4, AvcPoc0{10, 64, 74, 74}, true)!
	assert idr == AvcPoc0{2, 0, 2, 0}
	first := AvcPoc0Syntax{6, 1}.derive(4, idr, false)!
	assert first == AvcPoc0{6, 0, 6, 7}
	second := AvcPoc0Syntax{14, -1}.derive(4, first, false)!
	assert second == AvcPoc0{14, 0, 14, 13}
	third := AvcPoc0Syntax{6, 0}.derive(4, second, false)!
	assert third == AvcPoc0{6, 16, 22, 22}
	assert AvcPoc0Syntax{0, 0}.derive(16, AvcPoc0{65534, 0, 65534, 65534}, false)! == AvcPoc0{0, 65536, 65536, 65536}
	if _ := (AvcPoc0Syntax{9, 0}).derive(4, AvcPoc0{}, false) {
		assert false, 'accepted the POC backward wrap from 0 to -7'
	} else {
		assert err.msg() == 'AVC P picture order is not strictly increasing'
	}
}

fn test_avc_poc0_checks_bounds_and_truncation() ! {
	upper := AvcPoc0{14, 2147483632, 2147483646, 2147483646}
	assert AvcPoc0Syntax{15, 0}.derive(4, upper, false)! == AvcPoc0{15, 2147483632, 2147483647, 2147483647}
	overflow := [AvcPoc0Syntax{15, 1}, AvcPoc0Syntax{0, 0}]
	for syntax in overflow {
		if _ := syntax.derive(4, upper, false) {
			assert false, 'accepted out-of-range POC'
		} else {
			assert err.msg() == 'AVC picture order count exceeds signed 32-bit range'
		}
	}
	mut bits := Bits{
		data: [u8(0x02)]
		pos:  4
	}
	if _ := avc_poc0_header(mut bits, Sps{ poc_bits: 4 }, Pps{
		bottom_poc_present: true
	})
	{
		assert false, 'accepted a missing delta_pic_order_cnt_bottom'
	} else {
		assert err.msg() == 'truncated or invalid codec bit field'
	}
}

fn avc_poc_test_load(dir string, name string, count int) !(Track, []Sample) {
	data := os.read_bytes(os.join_path(dir, name + '.mp4'))!
	moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
	assert moofs.len == count
	init := parse_init(data[..moofs[0].start])!
	views := demux_fragment(init, data[moofs[0].start..])!
	assert views.len == count
	return init.tracks[0], views.map(Sample{ ...it, data: it.data.clone() })
}

fn avc_poc_test_compare(frame VideoFrame, pixels []u8, width int, height int) {
	assert frame.width == width && frame.height == height
	luma, chroma := width * height, width * height / 4
	assert frame.y == pixels[..luma]
	assert frame.cb == pixels[luma..luma + chroma]
	assert frame.cr == pixels[luma + chroma..]
}

fn avc_poc_test_reject(mut decoder AvcDecoder, sample Sample, reason string) ! {
	before := decoder.reference or { return error('missing POC reference before failure') }
	if _ := decoder.decode(sample) {
		assert false, 'unexpectedly accepted a POC test negative'
	} else {
		assert err.msg() == reason
	}
	after := decoder.reference or { return error('missing POC reference after failure') }
	assert before == after
}

fn test_avc_poc0_baseline_wrap_and_idr_seek() ! {
	dir := os.getenv('NICO_AVC_POC0_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_poc_test_load(dir, 'baseline_wrap', 20)!
	mut decoder := new_avc_decoder(track)!
	assert !decoder.pps.cabac && decoder.pps.bottom_poc_present
	assert decoder.sps.poc_bits == 4 && decoder.sps.frame_bits == 4 && decoder.sps.max_refs == 1
	visible := os.read_bytes(os.join_path(dir, 'baseline_wrap.yuv'))!
	assert visible.len == 20 * 384
	tops := [2, 6, 14, 22, 26, 30, 34, 38, 42, 46, 50, 54, 58, 62, 66, 70, 74, 78, 2, 6]!
	bottoms := [0, 7, 13, 22, 25, 30, 35, 37, 42, 47, 49, 54, 59, 61, 66, 71, 73, 78, 0, 7]!
	for i, sample in samples {
		if i == 2 {
			order_error := 'AVC P picture order is not strictly increasing'
			negatives := {
				'reorder':       order_error
				'duplicate':     order_error
				'field_overlap': order_error
				'modify_list':   'AVC reference list modifications are unsupported'
				'mmco5':         'AVC adaptive reference marking is unsupported'
				'nonref':        'unsupported or invalid AVC NAL unit'
				'bad_idr':       'invalid AVC IDR picture order count'
			}
			for name, reason in negatives {
				data := os.read_bytes(os.join_path(dir, name + '.avcc-sample'))!
				avc_poc_test_reject(mut decoder, Sample{
					...sample
					data: data
					sync: name == 'bad_idr'
				}, reason)!
			}
			// A new IDR with correct POC syntax and complete PCM but no RBSP stop bit.
			seek := samples[18]
			mut truncated := seek.data[..seek.data.len - 1].clone()
			binary.big_endian_put_u32(mut truncated, u32(truncated.len - 4))
			avc_poc_test_reject(mut decoder, Sample{ ...seek, data: truncated }, 'truncated or invalid codec bit field')!
		}
		out := decoder.decode(sample)!
		current := visible[i * 384..(i + 1) * 384]
		assert out.pts == sample.pts && out.timescale == sample.timescale
		avc_poc_test_compare(out, current, 16, 16)
		reference := decoder.reference or { return error('missing Baseline POC reference') }
		avc_poc_test_compare(reference.frames[0], current, 16, 16)
		top := tops[i]
		assert reference.pocs[0] == AvcPoc0{u32(top % 16), top - top % 16, top, bottoms[i]}
		assert reference.next_frame == u32(if i < 18 {
			(i + 1) % 16
		} else {
			i - 17
		})
		if i > 0 {
			assert visible[(i - 1) * 384..i * 384] != current
		}
	}
	// Seek back to the second IDR within the same decoder and retry its P.
	decoder.decode(samples[18])!
	avc_poc_test_compare(decoder.decode(samples[19])!, visible[19 * 384..], 16, 16)
}

fn test_avc_poc0_high_weighted_and_native_tail_gate() ! {
	dir := os.getenv('NICO_AVC_POC0_TESTDATA')
	if dir == '' {
		return
	}
	for name in ['high', 'high_delta'] {
		track, samples := avc_poc_test_load(dir, name, 3)!
		mut decoder := new_avc_decoder(track)!
		delta := name == 'high_delta'
		assert decoder.pps.cabac && decoder.pps.weighted_pred
		assert decoder.sps.poc_bits == 4 && decoder.pps.bottom_poc_present == delta
		visible := os.read_bytes(os.join_path(dir, name + '.yuv'))!
		coded := os.read_bytes(os.join_path(dir, name + '_coded.yuv'))!
		size, full_size := 345600, 353280
		assert visible.len == 3 * size && coded.len == 3 * full_size
		assert visible[..size] != visible[size..2 * size]
			&& visible[size..2 * size] == visible[2 * size..]
		tops := if delta { [0, 2, 5] } else { [0, 2, 4] }
		bottoms := if delta { [0, 3, 4] } else { tops }
		for i, sample in samples {
			if i == 2 {
				mut corrupt := sample.data.clone()
				corrupt << u8(0x80)
				binary.big_endian_put_u32(mut corrupt, u32(corrupt.len - 4))
				avc_poc_test_reject(mut decoder, Sample{ ...sample, data: corrupt }, 'invalid AVC CABAC trailing zero words')!
			}
			out := decoder.decode(sample)!
			assert out.pts == sample.pts && out.timescale == sample.timescale
			avc_poc_test_compare(out, visible[i * size..(i + 1) * size], 640, 360)
			reference := decoder.reference or { return error('missing High CABAC POC reference') }
			avc_poc_test_compare(reference.frames[0], coded[i * full_size..(i + 1) * full_size],
				640, 368)
			assert reference.pocs[0] == AvcPoc0{u32(tops[i]), 0, tops[i], bottoms[i]}
		}
	}
	track, native := avc_poc_test_load(dir, 'native_two_slots', 2)!
	mut decoder := new_avc_decoder(track)!
	assert decoder.sps.poc_bits == 4 && decoder.sps.max_refs == 2
	if _ := decoder.decode(native[0]) {
		assert false, 'accepted nonzero padding on a native x264 POC 0 IDR'
	} else {
		assert err.msg() == 'nonzero codec alignment padding'
	}
	assert decoder.reference == none
}
