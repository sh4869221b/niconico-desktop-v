module media

fn avc_cabac_i_models(qp int) AvcCabacModels {
	mut models := AvcCabacModels{}
	for pair in avc_cabac_i_params {
		models.contexts[pair[0]] = avc_cabac_context(i8(pair[1]), i8(pair[2]), qp)
	}
	return models
}

struct AvcCabacI16Macroblock {
	luma_mode   AvcPrediction
	chroma_mode int
	qp_delta    int
	luma_dc     AvcCoefficients
	luma_ac     AvcCabacAcBlocks
	chroma      AvcCabacChroma
}

struct AvcCabacI16State {
	present     bool
	chroma_mode int
	luma_dc     bool
	luma_ac     int
	cb_dc       bool
	cr_dc       bool
	cb_ac       int
	cr_ac       int
}

fn (mb AvcCabacI16Macroblock) state() AvcCabacI16State {
	return AvcCabacI16State{
		present:     true
		chroma_mode: mb.chroma_mode
		luma_dc:     mb.luma_dc.count != 0
		luma_ac:     mb.luma_ac.flags
		cb_dc:       mb.chroma.cb_dc.count != 0
		cr_dc:       mb.chroma.cr_dc.count != 0
		cb_ac:       mb.chroma.cb_ac.flags
		cr_ac:       mb.chroma.cr_ac.flags
	}
}

struct AvcCabacI16Neighbors {
	left  AvcCabacI16State
	above AvcCabacI16State
}

// Eq. 9-19: unavailable neighbours contribute one for the current intra MB.
fn (n AvcCabacI16Neighbors) dc_inc(left_dc bool, above_dc bool) int {
	return int(!n.left.present || left_dc) + 2 * int(!n.above.present || above_dc)
}

fn (n AvcCabacI16Neighbors) ac_edges(left_ac int, above_ac int, all_flags int) AvcCabacBlockEdges {
	return AvcCabacBlockEdges{
		left:  if n.left.present { left_ac } else { all_flags }
		above: if n.above.present { above_ac } else { all_flags }
	}
}

// Table 9-36 after the initial one and a zero termination bin.
fn avc_cabac_i16_macroblock(mut a AvcCabac, mut models AvcCabacModels,
	n AvcCabacI16Neighbors, previous_delta int) !AvcCabacI16Macroblock {
	has_luma_ac := models.bin(mut a, 6)! == 1
	chroma_pattern := if models.bin(mut a, 7)! == 1 { 1 + models.bin(mut a, 8)! } else { 0 }
	pred_mode := 2 * models.bin(mut a, 9)! + models.bin(mut a, 10)!
	chroma_inc := int(n.left.present && n.left.chroma_mode != 0) +
		int(n.above.present && n.above.chroma_mode != 0)
	mut chroma_mode := models.bin(mut a, 64 + chroma_inc)!
	if chroma_mode == 1 {
		for _ in 0 .. 2 {
			if models.bin(mut a, 67)! == 0 {
				break
			}
			chroma_mode++
		}
	}
	qp_delta := models.qp_delta(mut a, previous_delta)!
	luma_dc := if models.bin(mut a, 85 + n.dc_inc(n.left.luma_dc, n.above.luma_dc))! == 1 {
		models.residual(mut a, avc_cabac_i16_dc_layout)!
	} else {
		AvcCoefficients{}
	}
	mut luma_ac := AvcCabacAcBlocks{}
	if has_luma_ac {
		luma_ac = models.ac_blocks(mut a, avc_cabac_i16_ac_layout, 89, 4, n.ac_edges(n.left.luma_ac,
			n.above.luma_ac, 0xffff))!
		if luma_ac.flags == 0 {
			return error('High AVC CABAC I16 luma pattern marks empty AC blocks')
		}
	}
	chroma := models.chroma(mut a, chroma_pattern, AvcCabacChromaEdges{
		cb_dc_inc: n.dc_inc(n.left.cb_dc, n.above.cb_dc)
		cr_dc_inc: n.dc_inc(n.left.cr_dc, n.above.cr_dc)
		cb_ac:     n.ac_edges(n.left.cb_ac, n.above.cb_ac, 15)
		cr_ac:     n.ac_edges(n.left.cr_ac, n.above.cr_ac, 15)
	})!
	return AvcCabacI16Macroblock{
		luma_mode:   [AvcPrediction.vertical, .horizontal, .dc, .plane]![pred_mode]
		chroma_mode: chroma_mode
		qp_delta:    qp_delta
		luma_dc:     luma_dc
		luma_ac:     luma_ac
		chroma:      chroma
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
	chroma_mode := [AvcPrediction.dc, .horizontal, .vertical, .plane]![mb.chroma_mode]
	cb_dc := avc_chroma_dc(mb.chroma.cb_dc.values, chroma_qp)!
	cr_dc := avc_chroma_dc(mb.chroma.cr_dc.values, chroma_qp)!
	cb.write_cabac_intra(x, row, chroma_mode, cb_dc, mb.chroma.cb_ac, chroma_qp)!
	cr.write_cabac_intra(x, row, chroma_mode, cr_dc, mb.chroma.cr_ac, chroma_qp)!
}
