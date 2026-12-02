module media

import crypto.sha256
import encoding.binary
import encoding.hex
import os

struct AvcInter8Syntax {
	qp     int
	filter bool
mut:
	skip_count int
	positions  []int
	contexts   [3]int
	groups     int
	luma4      int
	p8_mbs     int
}

// Walk the native P syntax to assert genuine transform and skip use.
fn avc_inter8_syntax(decoder AvcDecoder, sample Sample, frame_num u32) !AvcInter8Syntax {
	width := decoder.sps.mb_width
	height := decoder.sps.mb_height
	count := width * height
	nal := avc_sample_nal(sample, decoder.length_size)!
	mut header := avc_cabac_vcl_reader(nal)!
	p_slice := avc_p_header(mut header, decoder.sps, decoder.pps, frame_num)!
	qp := p_slice.qp
	filter := p_slice.deblock
	mut entropy := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, count)!)!
	mut models := avc_cabac_p_models(qp)
	mut deltas := avc_motion_grid(width, height)
	mut states := []AvcCabacPState{len: count}
	mut previous_delta := 0
	mut syntax := AvcInter8Syntax{
		qp:     qp
		filter: filter.enabled
	}
	for pos in 0 .. count {
		left := if pos % width != 0 { states[pos - 1] } else { AvcCabacPState{} }
		above := if pos >= width { states[pos - width] } else { AvcCabacPState{} }
		mb := avc_cabac_p_macroblock(mut entropy, mut models, decoder.pps.transform8x8,
			AvcCabacPNeighbors{left, above}, previous_delta, pos, mut deltas, 1)!
		if mb.transform8x8 {
			syntax.positions << pos
			syntax.contexts[int(left.transform8x8) + int(above.transform8x8)]++
			for group in 0 .. 4 {
				if mb.pattern & (1 << group) != 0 {
					assert mb.luma8[group].any(it != 0)
					syntax.groups++
				}
			}
			if mb.mb_type == 3 {
				assert mb.part_count == 4
				for part in mb.parts[..4] {
					assert part.geometry.width == 8 && part.geometry.height == 8
				}
				syntax.p8_mbs++
			}
		} else if mb.luma_flags != 0 {
			syntax.luma4++
		}
		syntax.skip_count += int(mb.skipped)
		previous_delta = mb.qp_delta
		states[pos] = mb.state()
		entropy.end_macroblock(pos + 1 == count)!
	}
	return syntax
}

fn test_cabac_inter8_mixed_native_contexts() ! {
	// Native P1 from mixed_p8_64x32, generated offline by the fixture script.
	config := hex.decode('0164000affe100156764000aacb422d08000000300800000050789135001000668ee07cb22c0fdf8f800')!
	decoder := new_avc_decoder(Track{ config: config, id: 1, timescale: 5, codec: .avc })!
	sample := Sample{
		data: hex.decode('00000027419a23ff65c95f01523c8d094104741a4a69f94cafeba741afa6aa0c088be3e4499511a8310941')!
	}
	syntax := avc_inter8_syntax(decoder, sample, 1)!
	assert syntax.qp == 19 && syntax.filter
	assert syntax.positions == [0, 1, 3, 4, 6, 7]
	assert syntax.contexts == [3, 2, 1]!
	assert syntax.groups == 24 && syntax.luma4 == 2 && syntax.skip_count == 0
}

fn avc_inter8_fixture(dir string, name string, count int) !(Track, []Sample, []u8) {
	data := os.read_bytes(os.join_path(dir, name + '.mp4'))!
	moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
	assert moofs.len == count
	init := parse_init(data[..moofs[0].start])!
	views := demux_fragment(init, data[moofs[0].start..])!
	assert views.len == count
	// Own the payloads before the fixture's MP4 buffer leaves scope.
	return init.tracks[0], views.map(Sample{ ...it, data: it.data.clone() }), os.read_bytes(os.join_path(dir,
		name + '.yuv'))!
}

fn avc_inter8_compare(frame VideoFrame, reference []u8, index int, width int, height int) {
	assert frame.width == width && frame.height == height
	luma := width * height
	chroma := luma / 4
	start := index * (luma + 2 * chroma)
	assert frame.y == reference[start..start + luma]
	assert frame.cb == reference[start + luma..start + luma + chroma]
	assert frame.cr == reference[start + luma + chroma..start + luma + 2 * chroma]
}

fn avc_inter8_difference(first []u8, second []u8) int {
	assert first.len == second.len
	mut changes := 0
	for index, value in first {
		changes += int(value != second[index])
	}
	return changes
}

fn test_cabac_inter8_native_360p_after_truncated_p() ! {
	dir := os.getenv('NICO_AVC_CABAC_P8TRANSFORM_TESTDATA')
	if dir == '' {
		return
	}
	track, samples, visible := avc_inter8_fixture(dir, 'pan_p8_360p', 3)!
	coded := os.read_bytes(os.join_path(dir, 'pan_p8_360p_coded.yuv'))!
	unfiltered := os.read_bytes(os.join_path(dir, 'pan_p8_360p_unfiltered_p.yuv'))!
	size := 345600
	assert visible.len == 3 * size && coded.len == 3 * 353280
	assert sha256.sum(visible).hex() == '313118ee9f8533a248187d329fdd3d8010092b917e289fed5483ca57aae67b53'
	assert avc_inter8_difference(visible[..size], visible[size..2 * size]) == 40421
	assert visible[size..2 * size] == visible[2 * size..]
	assert unfiltered[..size] == visible[..size]
	assert avc_inter8_difference(unfiltered[size..2 * size], visible[size..2 * size]) == 186
	assert avc_inter8_difference(unfiltered[2 * size..], visible[2 * size..]) == 186
	mut decoder := new_avc_decoder(track)!
	p1 := avc_inter8_syntax(decoder, samples[1], 1)!
	assert p1.qp == 18 && p1.filter && p1.positions == [625]
	p2 := avc_inter8_syntax(decoder, samples[2], 2)!
	assert p2.qp == 31 && p2.skip_count == 920 && p2.positions.len == 0
	for index, sample in samples {
		if index == 1 {
			mut truncated := sample.data[..sample.data.len / 2].clone()
			binary.big_endian_put_u32(mut truncated, u32(truncated.len - 4))
			if _ := decoder.decode(Sample{ ...sample, data: truncated }) {
				assert false, 'accepted a truncated native inter 8x8 slice'
			}
		}
		out := decoder.decode(sample)!
		assert out.pts == sample.pts && out.timescale == sample.timescale
		avc_inter8_compare(out, visible, index, 640, 360)
		reference := decoder.reference or { return error('missing inter 8x8 reference') }
		avc_inter8_compare(reference.frames[0], coded, index, 640, 368)
	}
}

fn test_cabac_inter8_64x32_mixed_and_square_partitions() ! {
	dir := os.getenv('NICO_AVC_CABAC_P8TRANSFORM_TESTDATA')
	if dir == '' {
		return
	}
	track, samples, reference := avc_inter8_fixture(dir, 'mixed_p8_64x32', 4)!
	assert sha256.sum(reference).hex() == '5488f8e2f7963d4052e422c2ea8a181a7c1db8b4abd05ac1e5fb246fa9b3508b'
	mut decoder := new_avc_decoder(track)!
	p2 := avc_inter8_syntax(decoder, samples[2], 2)!
	assert p2.luma4 == 1 && p2.skip_count == 7 && p2.positions.len == 0
	assert avc_inter8_syntax(decoder, samples[3], 3)!.skip_count == 8
	for index, sample in samples {
		avc_inter8_compare(decoder.decode(sample)!, reference, index, 64, 32)
	}
	control := os.read_bytes(os.join_path(dir, 'mixed_p8_64x32_unfiltered_p.yuv'))!
	assert control[..3072] == reference[..3072]
	for start := 3072; start < reference.len; start += 3072 {
		assert avc_inter8_difference(control[start..start + 2048], reference[start..start + 2048]) == 4
		assert control[start + 2048..start + 3072] == reference[start + 2048..start + 3072]
	}
	square_track, square_samples, square_reference := avc_inter8_fixture(dir, 'squares_p8_64x32',
		2)!
	assert sha256.sum(square_reference).hex() == 'd0aa69df5f2671f936ccf40a54becca40e2d3ba62d9f844059b4924cdf7befee'
	mut square := new_avc_decoder(square_track)!
	syntax := avc_inter8_syntax(square, square_samples[1], 1)!
	assert syntax.positions == [2] && syntax.luma4 == 1 && syntax.p8_mbs == 1
	assert syntax.skip_count == 4
	for index, sample in square_samples {
		avc_inter8_compare(square.decode(sample)!, square_reference, index, 64, 32)
	}
}
