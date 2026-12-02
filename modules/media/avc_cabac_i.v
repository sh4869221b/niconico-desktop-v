module media

enum AvcCabacIntraKind {
	none
	nxn
	i16
}

fn avc_cabac_i_models(qp int) AvcCabacModels {
	mut models := AvcCabacModels{}
	for pair in avc_cabac_i_params {
		models.contexts[pair[0]] = avc_cabac_context(i8(pair[1]), i8(pair[2]), qp)
	}
	models.init_i8(qp)
	return models
}

struct AvcCabacI16Macroblock {
	luma_mode      AvcPrediction
	chroma_mode    int
	chroma_pattern int
	qp_delta       int
	luma_dc        AvcCoefficients
	luma_ac        AvcCabacAcBlocks
	chroma         AvcCabacChroma
}

struct AvcCabacIState {
	pattern      AvcCabacPattern
	i16          bool
	transform8x8 bool
	chroma_mode  int
	luma_dc      bool
	luma_flags   int
	cb_dc        bool
	cr_dc        bool
	cb_ac        int
	cr_ac        int
}

fn (mb AvcCabacI16Macroblock) state() AvcCabacIState {
	return AvcCabacIState{
		pattern:     AvcCabacPattern{true, if mb.luma_ac.flags != 0 { 15 } else { 0 }, mb.chroma_pattern}
		i16:         true
		chroma_mode: mb.chroma_mode
		luma_dc:     mb.luma_dc.count != 0
		luma_flags:  mb.luma_ac.flags
		cb_dc:       mb.chroma.cb_dc.count != 0
		cr_dc:       mb.chroma.cr_dc.count != 0
		cb_ac:       mb.chroma.cb_ac.flags
		cr_ac:       mb.chroma.cr_ac.flags
	}
}

struct AvcCabacINeighbors {
	left  AvcCabacIState
	above AvcCabacIState
}

// Eq. 9-20. Unavailable and I16 neighbours have an inferred zero flag.
fn (n AvcCabacINeighbors) transform_context() int {
	return 399 + int(n.left.transform8x8) + int(n.above.transform8x8)
}

// Eq. 9-19: unavailable neighbours contribute one for the current intra MB.
fn (n AvcCabacINeighbors) dc_inc(left_dc bool, above_dc bool) int {
	return int(!n.left.pattern.present || left_dc) + 2 * int(!n.above.pattern.present || above_dc)
}

fn (n AvcCabacINeighbors) ac_edges(left_ac int, above_ac int, all_flags int) AvcCabacBlockEdges {
	return AvcCabacBlockEdges{
		left:  if n.left.pattern.present { left_ac } else { all_flags }
		above: if n.above.pattern.present { above_ac } else { all_flags }
	}
}

fn (mut models AvcCabacModels) intra_chroma_mode(mut a AvcCabac, n AvcCabacINeighbors) !int {
	chroma_inc := int(n.left.chroma_mode != 0) + int(n.above.chroma_mode != 0)
	mut chroma_mode := models.bin(mut a, 64 + chroma_inc)!
	if chroma_mode == 1 {
		for _ in 0 .. 2 {
			if models.bin(mut a, 67)! == 0 {
				break
			}
			chroma_mode++
		}
	}
	return chroma_mode
}

fn (n AvcCabacINeighbors) chroma_edges() AvcCabacChromaEdges {
	return AvcCabacChromaEdges{
		cb_dc_inc: n.dc_inc(n.left.cb_dc, n.above.cb_dc)
		cr_dc_inc: n.dc_inc(n.left.cr_dc, n.above.cr_dc)
		cb_ac:     n.ac_edges(n.left.cb_ac, n.above.cb_ac, 15)
		cr_ac:     n.ac_edges(n.left.cr_ac, n.above.cr_ac, 15)
	}
}

enum AvcCabacIntraSlice {
	i
	p
	b
}

// Tables 9-36/37/39/41 after the initial one and a zero termination bin.
fn avc_cabac_i16_macroblock(mut a AvcCabac, mut models AvcCabacModels,
	n AvcCabacINeighbors, previous_delta int, slice AvcCabacIntraSlice) !AvcCabacI16Macroblock {
	contexts := match slice {
		.i { [6, 7, 8, 9, 10]! }
		.p { [18, 19, 19, 20, 20]! }
		.b { [33, 34, 34, 35, 35]! }
	}
	has_luma_ac := models.bin(mut a, contexts[0])! == 1
	chroma_pattern := if models.bin(mut a, contexts[1])! == 1 {
		1 + models.bin(mut a, contexts[2])!
	} else {
		0
	}
	pred_high := models.bin(mut a, contexts[3])!
	pred_low := models.bin(mut a, contexts[4])!
	pred_mode := 2 * pred_high + pred_low
	chroma_mode := models.intra_chroma_mode(mut a, n)!
	qp_delta := models.qp_delta(mut a, previous_delta)!
	luma_dc := if models.bin(mut a, 85 + n.dc_inc(n.left.luma_dc, n.above.luma_dc))! == 1 {
		models.residual(mut a, avc_cabac_i16_dc_layout)!
	} else {
		AvcCoefficients{}
	}
	mut luma_ac := AvcCabacAcBlocks{}
	if has_luma_ac {
		luma_ac = models.ac_blocks(mut a, avc_cabac_i16_ac_layout, 89, 4, n.ac_edges(n.left.luma_flags,
			n.above.luma_flags, 0xffff))!
		if luma_ac.flags == 0 {
			return error('High AVC CABAC I16 luma pattern marks empty AC blocks')
		}
	}
	chroma := models.chroma(mut a, chroma_pattern, n.chroma_edges())!
	return AvcCabacI16Macroblock{
		luma_mode:      [AvcPrediction.vertical, .horizontal, .dc, .plane]![pred_mode]
		chroma_mode:    chroma_mode
		chroma_pattern: chroma_pattern
		qp_delta:       qp_delta
		luma_dc:        luma_dc
		luma_ac:        luma_ac
		chroma:         chroma
	}
}

fn (mut plane AvcPlane) write_cabac_intra(x int, y int, mode AvcPrediction, dc [16]int,
	ac AvcCabacAcBlocks, qp int) ! {
	pred := avc_predict(plane.pixels, x * plane.edge, y * plane.edge, plane.stride, plane.edge,
		mode)!
	side := plane.edge / 4
	for pos in 0 .. side * side {
		res := avc_inverse_residual(ac.coeffs[pos].values, dc[pos], qp)!
		avc_write_intra(mut plane.pixels, pred, res, plane.edge, plane.stride, x, y, pos % side,
			pos / side)
	}
}

fn (mb AvcCabacI16Macroblock) reconstruct(x int, row int, qp int, chroma_qp int,
	mut y AvcPlane, mut cb AvcPlane, mut cr AvcPlane) ! {
	luma_dc := avc_luma_dc(mb.luma_dc.values, qp)!
	y.write_cabac_intra(x, row, mb.luma_mode, luma_dc, mb.luma_ac, qp)!
	mb.chroma.reconstruct_intra(x, row, mb.chroma_mode, chroma_qp, mut cb, mut cr)!
}

fn (c AvcCabacChroma) reconstruct_intra(x int, row int, mode int, qp int,
	mut cb AvcPlane, mut cr AvcPlane) ! {
	pred := [AvcPrediction.dc, .horizontal, .vertical, .plane]![mode]
	cb_dc := avc_chroma_dc(c.cb_dc.values, qp)!
	cr_dc := avc_chroma_dc(c.cr_dc.values, qp)!
	cb.write_cabac_intra(x, row, pred, cb_dc, c.cb_ac, qp)!
	cr.write_cabac_intra(x, row, pred, cr_dc, c.cr_ac, qp)!
}
