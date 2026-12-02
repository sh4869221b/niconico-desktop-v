module media

struct AvcCabacI4Macroblock {
	pattern     AvcCabacPattern
	chroma_mode int
	qp_delta    int
	luma        AvcCabacAcBlocks
	chroma      AvcCabacChroma
}

fn (mb AvcCabacI4Macroblock) state() AvcCabacIState {
	return AvcCabacIState{
		pattern:     mb.pattern
		chroma_mode: mb.chroma_mode
		luma_flags:  mb.luma.flags
		cb_dc:       mb.chroma.cb_dc.count != 0
		cr_dc:       mb.chroma.cr_dc.count != 0
		cb_ac:       mb.chroma.cb_ac.flags
		cr_ac:       mb.chroma.cr_ac.flags
	}
}

// Table 9-34 and 9.3.2.4. rem_intra4x4_pred_mode is coded LSB first.
fn (mut models AvcCabacModels) intra4_mode(mut a AvcCabac, predicted u8) !u8 {
	if models.bin(mut a, 68)! != 0 {
		return predicted
	}
	mut rem := u8(0)
	for shift in 0 .. 3 {
		rem |= u8(models.bin(mut a, 69)!) << shift
	}
	return if rem < predicted { rem } else { rem + 1 }
}

fn avc_cabac_i4_macroblock(mut a AvcCabac, mut models AvcCabacModels,
	n AvcCabacINeighbors, previous_delta int, transform8x8 bool, x int, row int, stride int,
	mut modes []u8) !AvcCabacI4Macroblock {
	// Neighbouring 8x8 flags are all zero in this subset (Eq. 9-20).
	if transform8x8 && models.bin(mut a, 399)! != 0 {
		return error('High AVC CABAC Intra_8x8 is unsupported')
	}
	for index in 0 .. 16 {
		bx, by := avc_block_position(index, 4)
		col := x * 4 + bx
		line := row * 4 + by
		pred := avc_predicted_mode4(modes, col, line, stride)
		modes[line * stride + col] = models.intra4_mode(mut a, pred)!
	}
	chroma_mode := models.intra_chroma_mode(mut a, n)!
	luma_pattern, chroma_pattern := models.patterns(mut a, n.left.pattern, n.above.pattern)!
	qp_delta := if luma_pattern != 0 || chroma_pattern != 0 {
		models.qp_delta(mut a, previous_delta)!
	} else {
		0
	}
	luma := models.luma4_blocks(mut a, luma_pattern, n.ac_edges(n.left.luma_flags, n.above.luma_flags,
		0xffff))!
	chroma := models.chroma(mut a, chroma_pattern, n.chroma_edges())!
	return AvcCabacI4Macroblock{
		pattern:     AvcCabacPattern{true, luma_pattern, chroma_pattern}
		chroma_mode: chroma_mode
		qp_delta:    qp_delta
		luma:        luma
		chroma:      chroma
	}
}

fn (mb AvcCabacI4Macroblock) reconstruct(x int, row int, qp int, chroma_qp int,
	modes []u8, mut y AvcPlane, mut cb AvcPlane, mut cr AvcPlane) ! {
	stride := y.stride / 4
	for index in 0 .. 16 {
		bx, by := avc_block_position(index, 4)
		col := x * 4 + bx
		line := row * 4 + by
		y.write_intra4(col, line, index, modes[line * stride + col], mb.luma.coeffs[by * 4 + bx],
			qp)!
	}
	mb.chroma.reconstruct_intra(x, row, mb.chroma_mode, chroma_qp, mut cb, mut cr)!
}
