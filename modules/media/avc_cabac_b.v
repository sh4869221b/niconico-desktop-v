module media

struct AvcBSliceHeader {
	qp      int
	deblock AvcDeblock
	poc     AvcPoc0
}

// 7.3.3 and 8.2.4.2.3. This subset uses the default lists and activates
// exactly one reference from each, with one retained anchor on each side.
fn avc_cabac_b_header(mut r Bits, sps Sps, pps Pps, reference AvcReference) !AvcBSliceHeader {
	if r.ue()! != 0 || r.ue()! !in [u32(1), 6] || r.ue()! != pps.id {
		return error('unsupported AVC non-reference slice header')
	}
	if sps.poc_bits == 0 {
		return error('High AVC B requires picture order count type 0')
	}
	// 7.4.2.1.1 and Annex E.2.1: Baseline and the High no-B
	// constraint forbid B. High set3 infers zero reorder when absent.
	if sps.compatibility & 0x84 != 0 {
		return error('AVC sequence profile constraints exclude B slices')
	}
	max_reorder := sps.motion.max_reorder or {
		if sps.compatibility & 0x10 != 0 { u32(0) } else { u32(16) }
	}

	if max_reorder == 0 {
		return error('AVC sequence VUI excludes picture reordering')
	}
	if reference.count != 2 {
		return error('High AVC B picture requires exactly two decoded reference anchors')
	}
	if r.read(sps.frame_bits)! != reference.next_frame {
		return error('AVC B frame_num does not follow its reference anchors')
	}
	syntax := avc_poc0_header(mut r, sps, pps)!
	future := reference.pocs[0]
	past := reference.pocs[1]
	poc := syntax.derive_fields(sps.poc_bits, future)!
	if past.last_field() >= poc.first_field() || poc.last_field() >= future.first_field() {
		return error('AVC B picture order does not lie strictly between its anchors')
	}
	r.read(1)! // direct_spatial_mv_pred_flag has no effect on explicit non-direct MBs.
	mut l0 := pps.l0_default
	mut l1 := pps.l1_default
	if r.read(1)! != 0 {
		l0 = r.ue()!
		l1 = r.ue()!
	}
	if l0 != 0 || l1 != 0 {
		return error('High AVC B requires one active reference per list')
	}
	if r.read(1)! != 0 || r.read(1)! != 0 {
		return error('AVC B reference list modifications are unsupported')
	}
	if pps.weighted_bipred != 0 {
		return error('High AVC B weighted biprediction is unsupported')
	}
	// A non-reference slice has no dec_ref_pic_marking().
	if r.ue()! != 0 {
		return error('High AVC CABAC B requires cabac_init_idc 0')
	}
	qp := avc_slice_qp(mut r, pps)!
	deblock := avc_deblock_header(mut r, pps.deblocking_flag)!
	return AvcBSliceHeader{qp, deblock, poc}
}

fn avc_cabac_b_models(qp int) AvcCabacModels {
	mut models := avc_cabac_p_models(qp)
	// Table 9-14, cabac_init_idc 0, ctxIdx 27–30 and 32. Explicit
	// B_L0_16x16 and B_L1_16x16 use only these type contexts.
	for i, pair in [[26, 67]!, [16, 90]!, [9, 104]!, [-46, 127]!]! {
		models.contexts[27 + i] = avc_cabac_context(i8(pair[0]), i8(pair[1]), qp)
	}
	models.contexts[32] = avc_cabac_context(1, 67, qp)
	return models
}

fn (mut models AvcCabacModels) b_list(mut a AvcCabac, mut skip AvcCabacSkipContexts,
	left bool, above bool, pos int) !u8 {
	if skip.read(mut a, left, above)! {
		return error('High AVC CABAC B_Skip is unsupported at macroblock ${pos}')
	}
	// Tables 9-37, 9-39 and 9-41: 0 is B_Direct_16x16, 100/101 select
	// L0/L1, and 11 is the prefix for the remaining types.
	if models.bin(mut a, 27 + int(left) + int(above))! == 0 {
		return error('High AVC CABAC B_Direct_16x16 is unsupported at macroblock ${pos}')
	}
	if models.bin(mut a, 30)! != 0 {
		return error('High AVC CABAC B macroblock type is outside explicit L0/L1 16x16 at macroblock ${pos}')
	}
	return u8(models.bin(mut a, 32)!)
}

// A decoded MB using the other list is spatially available, with refIdx=-1
// and a zero MV/MVD for this list. Preserve availability for C-to-D fallback.
fn (cell AvcMotionCell) for_b_list(list u8) AvcMotionCell {
	if cell.has_ref(list) {
		return cell
	}
	return AvcMotionCell{
		ready: cell.ready
		intra: true
	}
}

fn (grid AvcMotionGrid) predict_b(part AvcPartition, list u8) AvcMotion {
	x := part.x / 4
	y := part.y / 4
	a := grid.at(x - 1, y)
	b := grid.at(x, y - 1)
	mut c := grid.at(x + part.width / 4, y - 1)
	if !c.ready {
		c = grid.at(x - 1, y - 1)
	}
	return avc_motion_default(a.for_b_list(list), b.for_b_list(list), c.for_b_list(list),
		list)
}

fn (mut models AvcCabacModels) b_mvd(mut a AvcCabac, geometry AvcPartition, list u8, mut deltas AvcMotionGrid) !AvcMotion {
	x := geometry.x / 4
	y := geometry.y / 4
	left := deltas.at(x - 1, y).for_b_list(list).vector
	above := deltas.at(x, y - 1).for_b_list(list).vector
	mvd := AvcMotion{
		x: models.mvd(mut a, 40, avc_abs_diff(left.x, 0) + avc_abs_diff(above.x, 0))!
		y: models.mvd(mut a, 47, avc_abs_diff(left.y, 0) + avc_abs_diff(above.y, 0))!
	}
	deltas.store_cell(geometry, AvcMotionCell{ vector: mvd, ready: true, ref_idx: list })
	return mvd
}

fn avc_cabac_b_picture(nal []u8, sample Sample, sps Sps, pps Pps, reference AvcReference) !VideoFrame {
	if sample.sync {
		return error('AVC non-reference B is not a sync picture')
	}
	mut header := avc_cabac_vcl_reader(nal)!
	slice := avc_cabac_b_header(mut header, sps, pps, reference)!
	// With two straddling anchors the full lists are already inverse, so
	// the identical-list swap is inapplicable before truncation to one.
	anchors := [reference.frames[1], reference.frames[0]]!
	width := sps.mb_width * 16
	height := sps.mb_height * 16
	for anchor in anchors {
		if anchor.width != width || anchor.height != height || anchor.y.len != width * height
			|| anchor.cb.len != width * height / 4 || anchor.cr.len != width * height / 4 {
			return error('invalid stored AVC B reference plane geometry')
		}
	}
	blocks := sps.mb_width * sps.mb_height
	mut a := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, blocks)!)!
	// B keeps strict CABAC trailing validation even with the I/P compatibility option.
	mut models := avc_cabac_b_models(slice.qp)
	mut skip := avc_cabac_skip_contexts(.b, 0, slice.qp)!
	mut y := avc_plane(sps.mb_width, sps.mb_height, 16)
	mut cb := avc_plane(sps.mb_width, sps.mb_height, 8)
	mut cr := avc_plane(sps.mb_width, sps.mb_height, 8)
	mut deltas := avc_motion_grid(sps.mb_width, sps.mb_height)
	mut motion := avc_motion_grid(sps.mb_width, sps.mb_height)
	mut states := []AvcCabacIState{len: blocks}
	mut filter_qps := []u8{len: blocks}
	mut filter_transforms := []bool{len: blocks}
	mut qp := slice.qp
	mut previous_delta := 0
	for pos in 0 .. blocks {
		x := pos % sps.mb_width
		row := pos / sps.mb_width
		left, above := x > 0, row > 0
		n := AvcCabacINeighbors{
			left:  if left { states[pos - 1] } else { AvcCabacIState{} }
			above: if above { states[pos - sps.mb_width] } else { AvcCabacIState{} }
		}
		// Every decoded MB is non-skip and non-direct. Residual neighbours
		// stay available even when they use the opposite reference list.
		list := models.b_list(mut a, mut skip, left, above, pos)!
		part := avc_p_partition(pos, sps.mb_width, 0, 0)
		mvd := models.b_mvd(mut a, part, list, mut deltas)!
		res := models.inter_residual(mut a, pps.transform8x8, n, previous_delta) or {
			return error('High AVC CABAC B residual at macroblock ${pos}: ${err.msg()}')
		}
		qp = avc_qp_after_delta(qp, res.qp_delta)
		previous_delta = res.qp_delta
		pred := motion.predict_b(part, list)
		mv := AvcMotion{pred.x + mvd.x, pred.y + mvd.y}
		avc_predict_partition(anchors[list], part, mv, sps.motion, mut y.pixels, mut cb.pixels, mut
			cr.pixels)!
		motion.store_cell(part, AvcMotionCell{ vector: mv, ready: true, ref_idx: list })
		res.reconstruct(x, row, qp, pps.chroma_qp_offset, mut y, mut cb, mut cr)!
		states[pos] = res.state()
		filter_qps[pos] = u8(qp)
		filter_transforms[pos] = res.transform8x8
		a.end_macroblock(pos + 1 == blocks)!
	}
	if slice.deblock.enabled {
		// Each cell identifies its sole anchor through the list index. With
		// distinct anchors this is the same bS=1 test as for single-list P.
		picture := AvcDeblockPicture{
			width:        sps.mb_width
			height:       sps.mb_height
			qps:          filter_qps
			transform8x8: filter_transforms
			luma_counts:  y.counts
			motion_cells: motion.cells
		}
		slice.deblock.plane(mut y, picture, 0)
		slice.deblock.plane(mut cb, picture, pps.chroma_qp_offset)
		slice.deblock.plane(mut cr, picture, pps.chroma_qp_offset)
	}
	return avc_cabac_frame(sample, width, height, y.pixels, cb.pixels, cr.pixels)
}
