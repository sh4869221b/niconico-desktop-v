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
	if pps.weighted_bipred == 1 {
		return error('High AVC B explicit prediction weights are unsupported')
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
	// Table 9-14, cabac_init_idc 0, ctxIdx 27–32 for explicit B types.
	for i, pair in [[26, 67]!, [16, 90]!, [9, 104]!, [-46, 127]!,
		[-20, 104]!]! {
		models.contexts[27 + i] = avc_cabac_context(i8(pair[0]), i8(pair[1]), qp)
	}
	models.contexts[32] = avc_cabac_context(1, 67, qp)
	return models
}

enum AvcCabacBMode {
	l0
	l1
	bi
}

fn (mode AvcCabacBMode) uses(list int) bool {
	return mode == .bi || int(mode) == list
}

fn (mut models AvcCabacModels) b_mode(mut a AvcCabac, mut skip AvcCabacSkipContexts,
	left bool, above bool, pos int) !AvcCabacBMode {
	if skip.read(mut a, left, above)! {
		return error('High AVC CABAC B_Skip is unsupported at macroblock ${pos}')
	}
	// Tables 9-37, 9-39 and 9-41: 0 is direct, 100/101 select
	// L0/L1, and 110000 selects Bi 16x16.
	if models.bin(mut a, 27 + int(left) + int(above))! == 0 {
		return error('High AVC CABAC B_Direct_16x16 is unsupported at macroblock ${pos}')
	}
	if models.bin(mut a, 30)! == 0 {
		return if models.bin(mut a, 32)! == 0 { AvcCabacBMode.l0 } else { AvcCabacBMode.l1 }
	}
	for context in [31, 32, 32, 32] {
		if models.bin(mut a, context)! != 0 {
			return error('High AVC CABAC B macroblock type is outside explicit 16x16 at macroblock ${pos}')
		}
	}
	return .bi
}

fn avc_b_motion_grids(width int, height int) [2]AvcMotionGrid {
	return [avc_motion_grid(width, height), avc_motion_grid(width, height)]!
}

struct AvcBMotionPair {
	vectors [2]AvcMotion
}

fn (mut models AvcCabacModels) b_mvd(mut a AvcCabac, geometry AvcPartition, mode AvcCabacBMode,
	mut deltas [2]AvcMotionGrid) !AvcBMotionPair {
	x := geometry.x / 4
	y := geometry.y / 4
	mut vectors := [2]AvcMotion{}
	// The sole ref index of each active list is inferred as zero. Decode
	// L0 before L1 with shared probabilities and list-specific neighbours.
	for list in 0 .. 2 {
		if !mode.uses(list) {
			continue
		}
		left := deltas[list].at(x - 1, y).vector
		above := deltas[list].at(x, y - 1).vector
		mvd := AvcMotion{
			x: models.mvd(mut a, 40, avc_abs_diff(left.x, 0) + avc_abs_diff(above.x, 0))!
			y: models.mvd(mut a, 47, avc_abs_diff(left.y, 0) + avc_abs_diff(above.y, 0))!
		}
		deltas[list].store(geometry, mvd)
		vectors[list] = mvd
	}
	return AvcBMotionPair{vectors}
}

fn avc_b_predict_motion(mode AvcCabacBMode, part AvcPartition, deltas [2]AvcMotion,
	mut motion [2]AvcMotionGrid) [2]AvcMotion {
	mut vectors := [2]AvcMotion{}
	for list in 0 .. 2 {
		if mode.uses(list) {
			pred := motion[list].predict(part, false, 0)
			vectors[list] = AvcMotion{pred.x + deltas[list].x, pred.y + deltas[list].y}
			motion[list].store(part, vectors[list])
		} else {
			// An unused list has refIdx=-1. Its neighbour is still
			// spatially available for the above-right replacement rule.
			motion[list].store_cell(part, AvcMotionCell{ ready: true, intra: true })
		}
	}
	return vectors
}

struct AvcBWeights {
	l0 int = 32
	l1 int = 32
}

// 8.2.1 and 8.4.2.3.2. Differences must fit the normative signed range
// before clipping. The decoder uses short-term anchors exclusively.
fn avc_b_clipped_poc_delta(a int, b int) !int {
	delta := i64(a) - i64(b)
	if delta < -32768 || delta > 32767 {
		return error('AVC B picture order difference exceeds signed 16-bit range')
	}
	return avc_clip(int(delta) + 128, 255) - 128
}

fn avc_b_implicit_weights(past int, current int, future int) !AvcBWeights {
	td := avc_b_clipped_poc_delta(future, past)!
	tb := avc_b_clipped_poc_delta(current, past)!
	if td == 0 {
		return AvcBWeights{}
	}
	tx := (16384 + avc_abs_diff(td / 2, 0)) / td
	distance := avc_clip(((tb * tx + 32) >> 6) + 1024, 2047) - 1024
	w1 := distance >> 2
	if w1 < -64 || w1 > 128 {
		return AvcBWeights{}
	}
	return AvcBWeights{64 - w1, w1}
}

// The default 32:32 weights give the same rounded average as §8.4.2.3.1.
fn (weights AvcBWeights) sample(a u8, b u8) u8 {
	return u8(avc_clip((weights.l0 * int(a) + weights.l1 * int(b) + 32) >> 6, 255))
}

fn (weights AvcBWeights) combine(part AvcPartition, stride int, packed []u8, mut output []u8) {
	for row in 0 .. part.height {
		dst := (part.y + row) * stride + part.x
		src := row * part.width
		for x in 0 .. part.width {
			output[dst + x] = weights.sample(output[dst + x], packed[src + x])
		}
	}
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
	mut weights := AvcBWeights{}
	mut needs_implicit_weights := pps.weighted_bipred == 2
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
	mut deltas := avc_b_motion_grids(sps.mb_width, sps.mb_height)
	mut motion := avc_b_motion_grids(sps.mb_width, sps.mb_height)
	// Only the second predictor of the current 16x16 macroblock is needed.
	mut l1_y := []u8{len: 256}
	mut l1_cb := []u8{len: 64}
	mut l1_cr := []u8{len: 64}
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
		mode := models.b_mode(mut a, mut skip, left, above, pos)!
		part := avc_p_partition(pos, sps.mb_width, 0, 0)
		mvd := models.b_mvd(mut a, part, mode, mut deltas)!
		res := models.inter_residual(mut a, pps.transform8x8, n, previous_delta) or {
			return error('High AVC CABAC B residual at macroblock ${pos}: ${err.msg()}')
		}
		qp = avc_qp_after_delta(qp, res.qp_delta)
		previous_delta = res.qp_delta
		mv := avc_b_predict_motion(mode, part, mvd.vectors, mut motion)
		if mode == .bi {
			// A uni-only picture never uses the two-anchor POC difference.
			if needs_implicit_weights {
				weights = avc_b_implicit_weights(reference.pocs[1].first_field(), slice.poc.first_field(),
					reference.pocs[0].first_field())!
				needs_implicit_weights = false
			}
			avc_predict_partition(anchors[0], part, mv[0], sps.motion, mut y.pixels, mut
				cb.pixels, mut cr.pixels)!
			avc_predict_partition_into(anchors[1], part, mv[1], sps.motion, true, mut
				l1_y, mut l1_cb, mut l1_cr)!
			chroma := AvcPartition{part.x / 2, part.y / 2, 8, 8}
			weights.combine(part, width, l1_y, mut y.pixels)
			weights.combine(chroma, width / 2, l1_cb, mut cb.pixels)
			weights.combine(chroma, width / 2, l1_cr, mut cr.pixels)
		} else {
			list := int(mode)
			avc_predict_partition(anchors[list], part, mv[list], sps.motion, mut y.pixels, mut
				cb.pixels, mut cr.pixels)!
		}
		res.reconstruct(x, row, qp, pps.chroma_qp_offset, mut y, mut cb, mut cr)!
		states[pos] = res.state()
		filter_qps[pos] = u8(qp)
		filter_transforms[pos] = res.transform8x8
		a.end_macroblock(pos + 1 == blocks)!
	}
	if slice.deblock.enabled {
		picture := AvcDeblockPicture{
			width:        sps.mb_width
			height:       sps.mb_height
			qps:          filter_qps
			transform8x8: filter_transforms
			luma_counts:  y.counts
			motion_cells: motion[0].cells
			motion_l1:    motion[1].cells
		}
		slice.deblock.plane(mut y, picture, 0)
		slice.deblock.plane(mut cb, picture, pps.chroma_qp_offset)
		slice.deblock.plane(mut cr, picture, pps.chroma_qp_offset)
	}
	return avc_cabac_frame(sample, width, height, y.pixels, cb.pixels, cr.pixels)
}
