module media

struct AvcCabacI8Macroblock {
	pattern     AvcCabacPattern
	chroma_mode int
	qp_delta    int
	luma        [4][64]int
	chroma      AvcCabacChroma
}

// A coded 8x8 region contributes its inferred coded_block_flag to all
// four constituent 4x4 positions in later neighbours' CABAC contexts.
fn avc_luma8_flags(pattern int) int {
	mut flags := 0
	for index in 0 .. 4 {
		if pattern & (1 << index) != 0 {
			flags |= 0x33 << (2 * (index % 2) + 8 * (index / 2))
		}
	}
	return flags
}

fn (mb AvcCabacI8Macroblock) state() AvcCabacIState {
	return AvcCabacIState{
		pattern:      mb.pattern
		transform8x8: true
		chroma_mode:  mb.chroma_mode
		luma_flags:   avc_luma8_flags(mb.pattern.luma)
		cb_dc:        mb.chroma.cb_dc.count != 0
		cr_dc:        mb.chroma.cr_dc.count != 0
		cb_ac:        mb.chroma.cb_ac.flags
		cr_ac:        mb.chroma.cr_ac.flags
	}
}

fn avc_cabac_i8_macroblock(mut a AvcCabac, mut models AvcCabacModels, n AvcCabacINeighbors,
	previous_delta int, x int, row int, stride4 int, mut modes []u8) !AvcCabacI8Macroblock {
	for index in 0 .. 4 {
		col := x * 4 + 2 * (index % 2)
		line := row * 4 + 2 * (index / 2)
		// Eq. 8-72 uses the directly adjacent 4x4 cell for a 4x4 neighbour.
		predicted := avc_predicted_mode4(modes, col, line, stride4)
		mode := models.intra_nxn_mode(mut a, predicted)!
		for y in line .. line + 2 {
			for bx in col .. col + 2 {
				modes[y * stride4 + bx] = mode
			}
		}
	}
	chroma_mode := models.intra_chroma_mode(mut a, n)!
	luma_pattern, chroma_pattern := models.patterns(mut a, n.left.pattern, n.above.pattern)!
	qp_delta := if luma_pattern != 0 || chroma_pattern != 0 {
		models.qp_delta(mut a, previous_delta)!
	} else {
		0
	}
	mut luma := [4][64]int{}
	for index in 0 .. 4 {
		if luma_pattern & (1 << index) != 0 {
			luma[index] = models.residual8(mut a)!
		}
	}
	chroma := models.chroma(mut a, chroma_pattern, n.chroma_edges())!
	return AvcCabacI8Macroblock{
		pattern:     AvcCabacPattern{true, luma_pattern, chroma_pattern}
		chroma_mode: chroma_mode
		qp_delta:    qp_delta
		luma:        luma
		chroma:      chroma
	}
}

fn (mb AvcCabacI8Macroblock) reconstruct(x int, row int, qp int, chroma_qp int,
	modes []u8, mut y AvcPlane, mut cb AvcPlane, mut cr AvcPlane) ! {
	stride4 := y.stride / 4
	for index in 0 .. 4 {
		bx := x * 2 + index % 2
		by := row * 2 + index / 2
		mode := modes[by * 2 * stride4 + bx * 2]
		prediction := avc_predict8(y.pixels, bx * 8, by * 8, y.stride, mode)!
		for py in 0 .. 8 {
			start := (by * 8 + py) * y.stride + bx * 8
			for px in 0 .. 8 {
				y.pixels[start + px] = u8(prediction[py * 8 + px])
			}
		}
		if mb.pattern.luma & (1 << index) != 0 {
			y.add_residual8(bx, by, mb.luma[index], qp)!
		}
	}
	mb.chroma.reconstruct_intra(x, row, mb.chroma_mode, chroma_qp, mut cb, mut cr)!
}
