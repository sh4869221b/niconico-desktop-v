module media

import encoding.binary
import encoding.hex
import os

struct CabacI16Fixture {
	name      string
	idr       string
	pixels    [3]u8
	idr_dc    [3]int
	stop_bits int
}

const cabac_i16_fixtures = [
	CabacI16Fixture{
		name:      'luma_dc'
		idr:       '658884affeedcfe0523737'
		pixels:    [u8(96), 128, 128]!
		idr_dc:    [-79, 0, 0]!
		stop_bits: 80
	},
	CabacI16Fixture{
		name:      'color_dc'
		idr:       '658884affe841fc0a3bae46cb07aff'
		pixels:    [u8(100), 109, 115]!
		idr_dc:    [-69, -30, -21]!
		stop_bits: 112
	},
]!

fn cabac_i16_length_prefixed(raw string) ![]u8 {
	nal := hex.decode(raw)!
	mut data := []u8{len: 4, cap: 4 + nal.len}
	binary.big_endian_put_u32(mut data, u32(nal.len))
	data << nal
	return data
}

// Native avcC and slice bytes from the synthetic generator. Storing the
// vectors here keeps default tests offline and adds no media files.
fn cabac_i16_samples(fixture CabacI16Fixture) !(Track, []Sample) {
	track := Track{
		id:        1
		codec:     .avc
		timescale: 1200000
		config:    hex.decode('0164000affe100156764000aacb4f42000000300200000030141e244d401000668ee06cb22c0fdf8f800')!
	}
	mut samples := []Sample{}
	for i, raw in [fixture.idr, '419a235f64866d9c', '419a435ffec0'] {
		samples << Sample{
			track_id:  track.id
			data:      cabac_i16_length_prefixed(raw)!
			dts:       i64(240000 * i)
			pts:       i64(240000 * i)
			duration:  240000
			timescale: track.timescale
			sync:      i == 0
		}
	}
	return track, samples
}

fn cabac_i16_verify_syntax(decoder AvcDecoder, samples []Sample, fixture CabacI16Fixture) ! {
	idr := avc_sample_nal(samples[0], decoder.length_size)!
	mut header := avc_cabac_vcl_reader(idr)!
	slice := avc_slice_header(mut header, decoder.sps, decoder.pps)!
	assert slice.qp == 20
	assert !slice.deblock.enabled
	mut a := avc_cabac_start(header, avc_cabac_single_slice_budget(idr.len, 1)!)!
	mut models := avc_cabac_i_models(slice.qp)
	assert models.bin(mut a, 3)! == 1
	assert a.terminate()! == 0 // Compressed I16, not I_PCM.
	mb := avc_cabac_i16_macroblock(mut a, mut models)!
	assert mb.luma_dc.values[0] == fixture.idr_dc[0]
	assert mb.luma_dc.count == 1
	assert mb.chroma_dc.cb.values[0] == fixture.idr_dc[1]
	assert mb.chroma_dc.cr.values[0] == fixture.idr_dc[2]
	assert mb.chroma_dc.cb.count == int(fixture.idr_dc[1] != 0)
	assert mb.chroma_dc.cr.count == int(fixture.idr_dc[2] != 0)
	a.end_single_macroblock()!
	assert a.bits.pos == fixture.stop_bits

	p := avc_sample_nal(samples[1], decoder.length_size)!
	mut p_header := avc_cabac_vcl_reader(p)!
	qp, _ := avc_p_header(mut p_header, decoder.sps, decoder.pps, 1)!
	mut entropy := avc_cabac_start(p_header, avc_cabac_single_slice_budget(p.len, 1)!)!
	p_mb := avc_cabac_p_macroblock(mut entropy, qp, decoder.pps.transform8x8)!
	assert !p_mb.skipped
	assert p_mb.motion == AvcMotion{}
	assert p_mb.pattern == 0
	assert p_mb.chroma_dc.cb.values[0] == 1
	assert p_mb.chroma_dc.cr.values[0] == -1
	assert p_mb.chroma_dc.cb.count == 1
	assert p_mb.chroma_dc.cr.count == 1
	entropy.end_single_macroblock()!
	assert entropy.bits.pos == 54
}

fn cabac_i16_decode_planes(track Track, samples []Sample, fixture CabacI16Fixture) ![]u8 {
	mut decoder := new_avc_decoder(track)!
	cabac_i16_verify_syntax(decoder, samples, fixture)!
	mut result := []u8{cap: 3 * 384}
	for i, sample in samples {
		frame := decoder.decode(sample)!
		assert frame.pts == sample.pts
		assert frame.timescale == sample.timescale
		delta := if i == 0 { 0 } else { 1 }
		assert frame.y == []u8{len: 256, init: fixture.pixels[0]}
		assert frame.cb == []u8{len: 64, init: u8(int(fixture.pixels[1]) + delta)}
		assert frame.cr == []u8{len: 64, init: u8(int(fixture.pixels[2]) - delta)}
		result << frame.y
		result << frame.cb
		result << frame.cr
	}
	return result
}

fn test_cabac_i16_native_idr_and_chroma_dc_p_reference() ! {
	for fixture in cabac_i16_fixtures {
		track, samples := cabac_i16_samples(fixture)!
		assert cabac_i16_decode_planes(track, samples, fixture)!.len == 3 * 384
	}
}

fn test_cabac_i16_generated_fmp4_matches_ffmpeg() ! {
	dir := os.getenv('NICO_AVC_CABAC_I16_TESTDATA')
	if dir == '' {
		return
	}
	for fixture in cabac_i16_fixtures {
		data := os.read_bytes(os.join_path(dir, fixture.name + '.mp4'))!
		moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
		assert moofs.len == 3
		init := parse_init(data[..moofs[0].start])!
		samples := demux_fragment(init, data[moofs[0].start..])!
		embedded_track, embedded := cabac_i16_samples(fixture)!
		assert init.tracks[0].config == embedded_track.config
		assert samples.len == embedded.len
		for i, sample in samples {
			assert sample.data == embedded[i].data
		}
		expected := os.read_bytes(os.join_path(dir, fixture.name + '.yuv'))!
		assert cabac_i16_decode_planes(init.tracks[0], samples, fixture)! == expected
	}
}

fn test_cabac_i16_rejects_truncation_chroma_ac_and_bad_trailing_alignment() ! {
	track, samples := cabac_i16_samples(cabac_i16_fixtures[1])!
	mut decoder := new_avc_decoder(track)!
	decoder.decode(samples[0])!
	// Deliberate truncation with a matching length field reaches CABAC.
	for length in 5 .. samples[0].data.len {
		mut short := samples[0].data[..length].clone()
		binary.big_endian_put_u32(mut short, u32(length - 4))
		if _ := decoder.decode(Sample{ ...samples[0], data: short }) {
			assert false, 'accepted a truncated compressed IDR'
		}
	}
	// Independent synthetic x264 I16 with Cb column and Cr row stripes,
	// flat Y=128. It has chroma CBP=2, with a strict zero-aligned tail.
	unsupported := cabac_i16_length_prefixed('658884affeb09de0effd79f7cdfd1115a4dd150cdddccfc5c1752064c0')!
	if _ := decoder.decode(Sample{ ...samples[0], data: unsupported }) {
		assert false, 'accepted chroma AC in the DC-only I16 path'
	} else {
		assert err.msg() == 'High AVC CABAC chroma AC is unsupported'
	}
	p1 := decoder.decode(samples[1])!
	mut padding := samples[2].data.clone()
	padding[padding.len - 1] = 0xc1 // Exact native skip tail, invalid after the stop.
	if _ := decoder.decode(Sample{ ...samples[2], data: padding }) {
		assert false, 'accepted nonzero CABAC alignment'
	} else {
		assert err.msg() == 'nonzero codec alignment padding'
	}
	p2 := decoder.decode(samples[2])!
	assert p2.y == p1.y
	assert p2.cb == p1.cb
	assert p2.cr == p1.cr
}
