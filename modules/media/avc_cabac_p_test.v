module media

import encoding.binary
import os

fn cabac_p_fixture(name string) !(Track, []Sample, []u8) {
	override := os.getenv('NICO_AVC_CABAC_P_TESTDATA')
	dir := if override == '' {
		os.join_path(os.dir(@FILE), 'testdata', 'avc_cabac_p')
	} else {
		override
	}
	data := os.read_bytes(os.join_path(dir, name + '.mp4'))!
	moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
	assert moofs.len == 3
	init := parse_init(data[..moofs[0].start])!
	samples := demux_fragment(init, data[moofs[0].start..])!
	assert samples.len == 3
	track := init.tracks[0]
	assert track.config[1] == 100
	return track, samples, os.read_bytes(os.join_path(dir, name + '.yuv'))!
}

fn cabac_p_pixels(frame VideoFrame) []u8 {
	mut pixels := frame.y.clone()
	pixels << frame.cb
	pixels << frame.cr
	return pixels
}

fn cabac_p_trace(decoder AvcDecoder, sample Sample) !(AvcCabacPMacroblock, int) {
	nal := avc_sample_nal(sample, decoder.length_size)!
	mut header := avc_cabac_vcl_reader(nal)!
	p_slice := avc_p_header(mut header, decoder.sps, decoder.pps, 1)!
	qp := p_slice.qp
	deblock := p_slice.deblock
	assert qp == 20
	assert !deblock.enabled
	mut a := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, 1)!)!
	mut models := avc_cabac_p_models(qp)
	mut deltas := avc_motion_grid(1, 1)
	mb := avc_cabac_p_macroblock(mut a, mut models, decoder.pps.transform8x8, AvcCabacPNeighbors{},
		0, 0, mut deltas, 1)!
	a.end_macroblock(true)!
	return mb, a.bits.pos
}

fn test_cabac_p_matches_native_mvd_residual_and_full_reference() ! {
	track, samples, oracle := cabac_p_fixture('cabac_p')!
	assert oracle.len == 3 * 384
	mut decoder := new_avc_decoder(track)!
	assert decoder.pps.cabac
	assert decoder.pps.transform8x8
	if _ := decode_avc(track, samples[0]) {
		assert false, 'Baseline-only IDR API accepted High'
	}
	first := decoder.decode(samples[0])!
	assert cabac_p_pixels(first) == oracle[..384]

	// Independent ITU trace of native libx264 P1 (QP 20, idc 0).
	mb, consumed := cabac_p_trace(decoder, samples[1])!
	assert !mb.skipped
	assert mb.parts[0].mvd == AvcMotion{
		x: 8
	}
	assert mb.pattern == 1
	assert mb.luma_blocks[0].count == 1
	assert mb.luma_blocks[0].values == [7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]!
	assert mb.luma_blocks[1..].all(it.count == 0)
	assert consumed == 76 // 84 including the NAL header; four alignment zero bits.

	second := decoder.decode(samples[1])!
	assert cabac_p_pixels(second) == oracle[384..768]
	assert second.pts == samples[1].pts
	assert second.timescale == samples[1].timescale
	// An integer motion-only control with a two-luma/one-chroma sample shift.
	for y in 0 .. 16 {
		for x in 0 .. 16 {
			delta := if x < 4 && y < 4 { 11 } else { 0 }
			assert int(second.y[y * 16 + x]) == int(first.y[y * 16 + avc_clip(x + 2, 15)]) + delta
		}
	}
	for y in 0 .. 8 {
		for x in 0 .. 8 {
			from := y * 8 + avc_clip(x + 1, 7)
			assert second.cb[y * 8 + x] == first.cb[from]
			assert second.cr[y * 8 + x] == first.cr[from]
		}
	}

	third := decoder.decode(samples[2])!
	assert cabac_p_pixels(third) == oracle[768..]
	assert cabac_p_pixels(third) == cabac_p_pixels(second)
}

fn test_cabac_p_matches_ac_scan_and_native_escape_paths() ! {
	motions := [8, 8, 16]!
	counts := [14, 1, 1]!
	levels := [
		[0, -1, -4, 2, -1, 0, 1, 1, -4, 1, -7, -2, 2, 1, -2, -2]!,
		[21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]!,
		[-7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]!,
	]!
	for i, name in ['cabac_p_ac', 'cabac_p_level_escape', 'cabac_p_mv_escape'] {
		track, samples, oracle := cabac_p_fixture(name)!
		mut decoder := new_avc_decoder(track)!
		mb, _ := cabac_p_trace(decoder, samples[1])!
		assert !mb.skipped
		assert mb.parts[0].mvd == AvcMotion{
			x: motions[i]
		}
		assert mb.pattern == 1
		assert mb.luma_blocks[0].count == counts[i]
		assert mb.luma_blocks[0].values == levels[i]
		assert mb.luma_blocks[1..].all(it.count == 0)
		assert oracle.len == samples.len * 384
		for j, sample in samples {
			assert cabac_p_pixels(decoder.decode(sample)!) == oracle[j * 384..(j + 1) * 384]
		}
		assert oracle[384..768] == oracle[768..]
	}
}

fn test_cabac_p_rejects_truncated_and_unsupported_slices_without_advancing_reference() ! {
	track, samples, oracle := cabac_p_fixture('cabac_p')!
	mut decoder := new_avc_decoder(track)!
	decoder.decode(samples[0])!
	// Keep the fMP4 NAL length consistent, so truncation reaches the CABAC parser.
	for length in 5 .. samples[1].data.len {
		mut short := samples[1].data[..length].clone()
		binary.big_endian_put_u32(mut short, u32(length - 4))
		if _ := decoder.decode(Sample{ ...samples[1], data: short }) {
			assert false, 'accepted a proper prefix of the non-skip P slice'
		}
	}
	assert cabac_p_pixels(decoder.decode(samples[1])!) == oracle[384..768]

	// Restore the native libx264 P2 byte after the stop bit as a negative control.
	mut padding := samples[2].data.clone()
	assert padding.last() == 0xc0
	padding[padding.len - 1] = 0xc1
	if _ := decoder.decode(Sample{ ...samples[2], data: padding }) {
		assert false, 'accepted nonzero alignment after P_Skip termination'
	} else {
		assert err.msg() == 'nonzero codec alignment padding'
	}

	// The conforming B from the engine fixture is still unsupported as a picture.
	mut b := [u8(0), 0, 0, 7, 0x01, 0x9e, 0x44, 0x8f, 0xff, 0xe0, 0x80]
	if _ := decoder.decode(Sample{ ...samples[2], data: b }) {
		assert false, 'accepted a B picture'
	} else {
		assert err.msg() == 'High AVC B requires picture order count type 0'
	}
	b[4] = 0x41
	if _ := decoder.decode(Sample{ ...samples[2], data: b }) {
		assert false, 'accepted a B slice header on a reference NAL'
	} else {
		assert err.msg() == 'unsupported AVC P slice header'
	}
	assert cabac_p_pixels(decoder.decode(samples[2])!) == oracle[768..]
}
