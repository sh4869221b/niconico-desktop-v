module media

fn (mut a AvcCabac) end_macroblock(last bool) ! {
	if (a.terminate()! == 1) != last {
		return error('High AVC CABAC slice end does not match picture geometry')
	}
	if last {
		a.finish_slice()!
	}
}

fn avc_cabac_frame(sample Sample, width int, height int, y []u8, cb []u8, cr []u8) VideoFrame {
	return VideoFrame{
		width:     width
		height:    height
		y:         y
		cb:        cb
		cr:        cr
		pts:       sample.pts
		timescale: sample.timescale
	}
}

fn (mut plane AvcPlane) add_cabac_chroma(x int, y int, coeffs AvcCoefficients, ac AvcCabacAcBlocks, qp int) ! {
	if coeffs.count == 0 && ac.flags == 0 {
		return
	}
	dc := avc_chroma_dc(coeffs.values, qp)!
	for pos in 0 .. 4 {
		plane.add_residual_block(x * 2 + pos % 2, y * 2 + pos / 2, ac.coeffs[pos].values,
			dc[pos], qp)!
	}
}

fn avc_cabac_idr(nal []u8, sample Sample, sps Sps, pps Pps, options AvcDecoderOptions) !AvcDecodedPicture {
	if !sample.sync {
		return error('AVC IDR needs a sync sample')
	}
	mut header := avc_cabac_vcl_reader(nal)!
	slice := avc_slice_header(mut header, sps, pps)!
	if slice.long_term {
		return error('High AVC CABAC IDR needs a short-term reference')
	}
	poc := slice.poc.derive(sps.poc_bits, AvcPoc0{}, true)!
	blocks := sps.mb_width * sps.mb_height
	budget := avc_cabac_idr_budget(nal.len, blocks, options.allow_dense_cabac_idr)!
	mut a := avc_cabac_start(header, budget)!
	a.padding_policy = options.cabac_padding_policy(false)
	return AvcDecodedPicture{
		frame: avc_cabac_idr_rows(mut a, sample, sps.mb_width, sps.mb_height, pps, slice)!
		poc:   poc
	}
}

// Full-width raster rows. In a separate slice, row zero has no neighbours above.
fn avc_cabac_idr_rows(mut a AvcCabac, sample Sample, width int, height int, pps Pps,
	slice AvcSliceHeader) !VideoFrame {
	blocks := width * height
	mut models := avc_cabac_i_models(slice.qp)
	mut y := avc_plane(width, height, 16)
	mut cb := avc_plane(width, height, 8)
	mut cr := avc_plane(width, height, 8)
	mut states := []AvcCabacIState{len: blocks}
	mut modes := []u8{len: blocks * 16, init: avc_intra4_dc}
	mut filter_qps := []u8{len: blocks}
	mut filter_transforms := []bool{len: blocks}
	mut qp := slice.qp
	mut previous_delta := 0
	for pos in 0 .. blocks {
		x := pos % width
		row := pos / width
		n := AvcCabacINeighbors{
			left:  if x > 0 { states[pos - 1] } else { AvcCabacIState{} }
			above: if row > 0 { states[pos - width] } else { AvcCabacIState{} }
		}
		// Table 9-36: zero selects I_NxN; a one followed by a terminating
		// one selects I_PCM. Available I_NxN neighbours contribute zero.
		is_i16 := models.bin(mut a, 3 + int(n.left.i16) + int(n.above.i16))! == 1
		if is_i16 && a.terminate()! == 1 {
			if blocks != 1 {
				return error('High AVC CABAC I_PCM requires a single macroblock')
			}
			if slice.deblock.enabled {
				return error('High AVC CABAC I_PCM requires disabled deblocking')
			}
			return avc_cabac_pcm(sample, a)
		}
		state, next_qp, delta := avc_cabac_apply_intra(mut a, mut models, if is_i16 {
			AvcCabacIntraKind.i16
		} else {
			AvcCabacIntraKind.nxn
		}, pps, .i, n, x, row, qp, previous_delta, mut modes, mut y, mut cb, mut cr)!
		qp = next_qp
		previous_delta = delta
		states[pos] = state
		filter_transforms[pos] = state.transform8x8
		filter_qps[pos] = u8(qp)
		a.end_macroblock(pos + 1 == blocks)!
	}
	// Intra prediction uses unfiltered edges until these rows are complete.
	// Separate idc=2 bands filter only their own rows, so neither can cross the seam.
	if slice.deblock.enabled {
		picture := AvcDeblockPicture{
			width:        width
			height:       height
			qps:          filter_qps
			transform8x8: filter_transforms
		}
		slice.deblock.plane(mut y, picture, 0)
		slice.deblock.plane(mut cb, picture, pps.chroma_qp_offset)
		slice.deblock.plane(mut cr, picture, pps.chroma_qp_offset)
	}
	return avc_cabac_frame(sample, y.stride, height * 16, y.pixels, cb.pixels, cr.pixels)
}

fn avc_cabac_two_slice_idr(access AvcAccessUnit, sample Sample, sps Sps,
	pps Pps) !AvcDecodedPicture {
	if !sample.sync {
		return error('AVC IDR needs a sync sample')
	}
	mut first_bits := avc_cabac_vcl_reader(access.first)!
	mut second_bits := avc_cabac_vcl_reader(access.second)!
	first := avc_slice_header(mut first_bits, sps, pps)!
	second := avc_idr_slice_header(mut second_bits, sps, pps, true)!
	if first.idr_id != second.idr_id || first.no_output != second.no_output
		|| first.poc != second.poc {
		return error('AVC two-slice IDR headers disagree on picture identity')
	}
	if first.long_term || second.long_term || first.deblock_idc == 0
		|| first.deblock_idc != second.deblock_idc {
		return error('AVC two-slice IDR requires short-term marking and matching deblocking idc 1 or 2')
	}
	width := sps.mb_width
	blocks := width * sps.mb_height
	if second.first_mb == 0 || second.first_mb >= u32(blocks) || second.first_mb % u32(width) != 0 {
		return error('AVC second IDR slice must start at an interior macroblock row')
	}
	rows := int(second.first_mb) / width
	poc := first.poc.derive(sps.poc_bits, AvcPoc0{}, true)!
	// 7.4.2.10. Both escaped VCL lengths and the picture's macroblocks
	// contribute once, even though the arithmetic engine restarts.
	budget := avc_cabac_single_slice_budget(access.first.len + access.second.len, blocks)!
	mut a := avc_cabac_start(first_bits, budget)!
	top := avc_cabac_idr_rows(mut a, sample, width, rows, pps, first)!
	mut b := avc_cabac_start(second_bits, a.bins_left)!
	bottom := avc_cabac_idr_rows(mut b, sample, width, sps.mb_height - rows, pps, second)!
	return AvcDecodedPicture{
		frame: avc_cabac_frame(sample, width * 16, sps.mb_height * 16, avc_join_rows(top.y,
			bottom.y), avc_join_rows(top.cb, bottom.cb), avc_join_rows(top.cr, bottom.cr))
		poc:   poc
	}
}

fn avc_join_rows(top []u8, bottom []u8) []u8 {
	mut pixels := []u8{cap: top.len + bottom.len}
	pixels << top
	pixels << bottom
	return pixels
}

fn avc_cabac_pcm(sample Sample, a AvcCabac) !VideoFrame {
	mut pcm := a.bits
	pcm.zero_align()!
	if pcm.data.len - pcm.pos / 8 < 384 {
		return error('truncated AVC I_PCM macroblock')
	}
	mut y := avc_plane(1, 1, 16)
	mut cb := avc_plane(1, 1, 8)
	mut cr := avc_plane(1, 1, 8)
	y.decode_pcm(mut pcm, 0, 0)
	cb.decode_pcm(mut pcm, 0, 0)
	cr.decode_pcm(mut pcm, 0, 0)
	// Section 9.3.1.2: restart the engine without resetting the bin budget.
	// Only the slice-end bin follows this sole PCM macroblock.
	mut restarted := avc_cabac_start(pcm, a.bins_left)!
	restarted.end_macroblock(true)!
	return avc_cabac_frame(sample, 16, 16, y.pixels, cb.pixels, cr.pixels)
}

fn avc_cabac_p_picture(nal []u8, sample Sample, sps Sps, pps Pps, reference AvcReference, options AvcDecoderOptions) !AvcDecodedPicture {
	if nal[0] & 0x60 == 0 {
		return error('High AVC CABAC requires a reference P picture')
	}
	mut header := avc_cabac_vcl_reader(nal)!
	slice := avc_p_header(mut header, sps, pps, reference.next_frame)!
	poc := slice.poc.derive(sps.poc_bits, reference.pocs[0], false)!
	if reference.latest_b && poc.first_field() <= reference.b_group_end {
		return error('AVC P picture order does not follow the reference B group')
	}
	deblock := slice.deblock
	max_pic_num := 1 << sps.frame_bits
	marking := reference.mmco1_removals(slice.mmco1_differences, max_pic_num, 'P')!
	// The current slice still predicts from the pre-marking DPB.
	reference_slots := slice.modifications.slots(slice.active_refs, reference, max_pic_num)!
	width := sps.mb_width * 16
	height := sps.mb_height * 16
	for index in 0 .. slice.active_refs {
		previous := reference.frames[reference_slots[index]]
		if previous.width != width || previous.height != height || previous.y.len != width * height
			|| previous.cb.len != width * height / 4 || previous.cr.len != width * height / 4 {
			return error('invalid stored AVC reference plane geometry')
		}
	}
	blocks := sps.mb_width * sps.mb_height
	budget := avc_cabac_single_slice_budget(nal.len, blocks)!
	mut a := avc_cabac_start(header, budget)!
	if options.allow_dense_cabac_p_bypass && blocks > 1 {
		// Charge additional work only for bypass bins, and preserve the
		// engine's absolute limit even when every credit is spent.
		a.bypass_credit = avc_clip(avc_clip(8 * nal.len, 2048 * blocks), avc_cabac_max_bins - budget)
	}
	a.padding_policy = options.cabac_padding_policy(false)
	mut models := avc_cabac_p_models(slice.qp)
	mut y := avc_plane(sps.mb_width, sps.mb_height, 16)
	mut cb := avc_plane(sps.mb_width, sps.mb_height, 8)
	mut cr := avc_plane(sps.mb_width, sps.mb_height, 8)
	mut states := []AvcCabacPState{len: blocks}
	mut modes := []u8{len: blocks * 16, init: avc_intra4_dc}
	mut filter_qps := []u8{len: blocks}
	mut filter_transforms := []bool{len: blocks}
	mut filter_intra := []bool{len: blocks}
	mut deltas := avc_motion_grid(sps.mb_width, sps.mb_height)
	mut motion_grid := avc_motion_grid(sps.mb_width, sps.mb_height)
	mut qp := slice.qp
	mut previous_delta := 0
	for pos in 0 .. blocks {
		x := pos % sps.mb_width
		row := pos / sps.mb_width
		n := AvcCabacPNeighbors{
			left:  if x > 0 { states[pos - 1] } else { AvcCabacPState{} }
			above: if row > 0 { states[pos - sps.mb_width] } else { AvcCabacPState{} }
		}
		mb := avc_cabac_p_macroblock(mut a, mut models, pps.transform8x8, n, previous_delta,
			pos, mut deltas, slice.active_refs)!
		if mb.intra_kind != .none {
			if pps.constrained_intra {
				return error('High AVC CABAC constrained intra prediction in P is unsupported')
			}
			neighbors := AvcCabacINeighbors{n.left.AvcCabacIState, n.above.AvcCabacIState}
			state, next_qp, delta := avc_cabac_apply_intra(mut a, mut models, mb.intra_kind,
				pps, .p, neighbors, x, row, qp, previous_delta, mut modes, mut y, mut
				cb, mut cr)!
			qp = next_qp
			previous_delta = delta
			states[pos] = AvcCabacPState{
				AvcCabacIState: state
			}
			filter_intra[pos] = true
			// A decoded intra neighbour is spatially available, with refIdx=-1.
			motion_grid.store_cell(avc_p_partition(pos, sps.mb_width, 0, 0), AvcMotionCell{
				ready: true
				intra: true
			})
		} else {
			previous_delta = mb.qp_delta
			qp = avc_qp_after_delta(qp, mb.qp_delta)
			for index in 0 .. mb.part_count {
				part := mb.parts[index].geometry
				mvd := mb.parts[index].mvd
				ref_idx := mb.parts[index].ref_idx
				predictor := motion_grid.predict(part, mb.skipped, ref_idx)
				motion := AvcMotion{
					x: predictor.x + mvd.x
					y: predictor.y + mvd.y
				}
				avc_predict_partition(reference.frames[reference_slots[ref_idx]], part,
					motion, sps.motion, mut y.pixels, mut cb.pixels, mut cr.pixels)!
				slice.weights.entries[ref_idx].apply(part, mut y, mut cb, mut cr)
				motion_grid.store_cell(part, AvcMotionCell{
					vector:  motion
					ready:   true
					ref_idx: ref_idx
				})
			}
			mb.AvcCabacInterResidual.reconstruct(x, row, qp, pps.chroma_qp_offset, mut
				y, mut cb, mut cr)!
			states[pos] = mb.state()
		}
		filter_qps[pos] = u8(qp)
		filter_transforms[pos] = states[pos].transform8x8
		a.end_macroblock(pos + 1 == blocks)!
	}
	if deblock.enabled {
		picture := AvcDeblockPicture{
			width:        sps.mb_width
			height:       sps.mb_height
			qps:          filter_qps
			transform8x8: filter_transforms
			intra_mbs:    filter_intra
			luma_counts:  y.counts
			motion_cells: motion_grid.cells
			p_ref_slots:  reference_slots[..slice.active_refs]
		}
		deblock.plane(mut y, picture, 0)
		deblock.plane(mut cb, picture, pps.chroma_qp_offset)
		deblock.plane(mut cr, picture, pps.chroma_qp_offset)
	}
	col_zero := if sps.direct_8x8 && sps.poc_bits != 0 && sps.max_refs >= 2 {
		avc_colocated_zero_masks(motion_grid, AvcMotionGrid{}, sps.mb_width, sps.mb_height)
	} else {
		[]u8{}
	}
	return AvcDecodedPicture{
		frame:    avc_cabac_frame(sample, width, height, y.pixels, cb.pixels, cr.pixels)
		poc:      poc
		col_zero: col_zero
		marking:  marking
	}
}

fn (res AvcCabacInterResidual) reconstruct(x int, row int, qp int, chroma_qp_offset int,
	mut y AvcPlane, mut cb AvcPlane, mut cr AvcPlane) ! {
	if res.pattern == 0 && res.chroma_pattern == 0 {
		return
	}
	chroma_qp := avc_chroma_qp(qp, chroma_qp_offset)
	y.add_cabac_inter_luma(x, row, res, qp)!
	cb.add_cabac_chroma(x, row, res.chroma.cb_dc, res.chroma.cb_ac, chroma_qp)!
	cr.add_cabac_chroma(x, row, res.chroma.cr_dc, res.chroma.cr_ac, chroma_qp)!
}

fn (mut plane AvcPlane) add_cabac_inter_luma(x int, row int, mb AvcCabacInterResidual, qp int) ! {
	stride4 := plane.stride / 4
	if mb.transform8x8 {
		for index in 0 .. 4 {
			if mb.pattern & (1 << index) != 0 {
				plane.add_residual8(x * 2 + index % 2, row * 2 + index / 2, mb.luma8[index],
					qp)!
			}
		}
		// 8.7.2.1. An 8x8 block with coefficients gives bS=2 at every
		// eligible edge segment touching its footprint, including chroma.
		for index in 0 .. 16 {
			if mb.luma_flags & (1 << index) != 0 {
				plane.counts[(row * 4 + index / 4) * stride4 + x * 4 + index % 4] = 1
			}
		}
		return
	}
	for index, block in mb.luma_blocks {
		if block.count != 0 {
			col4 := x * 4 + index % 4
			row4 := row * 4 + index / 4
			plane.counts[row4 * stride4 + col4] = block.count
			dc := avc_scale4(block.values[0], qp, 0)!
			plane.add_residual_block(col4, row4, block.values, dc, qp)!
		}
	}
}

// I, P and B slices share prediction and reconstruction. I16's type
// suffix uses slice-specific contexts in avc_cabac_i16_macroblock.
fn avc_cabac_apply_intra(mut a AvcCabac, mut models AvcCabacModels, kind AvcCabacIntraKind,
	pps Pps, slice AvcCabacIntraSlice, n AvcCabacINeighbors, x int, row int, qp int, previous_delta int,
	mut modes []u8, mut y AvcPlane, mut cb AvcPlane, mut cr AvcPlane) !(AvcCabacIState, int, int) {
	if kind == .i16 {
		mb := avc_cabac_i16_macroblock(mut a, mut models, n, previous_delta, slice)!
		next_qp := avc_qp_after_delta(qp, mb.qp_delta)
		mb.reconstruct(x, row, next_qp, avc_chroma_qp(next_qp, pps.chroma_qp_offset), mut
			y, mut cb, mut cr)!
		return mb.state(), next_qp, mb.qp_delta
	}

	stride4 := y.stride / 4
	if pps.transform8x8 && models.bin(mut a, n.transform_context())! == 1 {
		mb := avc_cabac_i8_macroblock(mut a, mut models, n, previous_delta, x, row, stride4, mut
			modes)!
		next_qp := avc_qp_after_delta(qp, mb.qp_delta)
		mb.reconstruct(x, row, next_qp, avc_chroma_qp(next_qp, pps.chroma_qp_offset),
			modes, mut y, mut cb, mut cr)!
		return mb.state(), next_qp, mb.qp_delta
	}
	mb := avc_cabac_i4_macroblock(mut a, mut models, n, previous_delta, x, row, stride4, mut
		modes)!
	next_qp := avc_qp_after_delta(qp, mb.qp_delta)
	mb.reconstruct(x, row, next_qp, avc_chroma_qp(next_qp, pps.chroma_qp_offset), modes, mut
		y, mut cb, mut cr)!
	return mb.state(), next_qp, mb.qp_delta
}
