module media

// H.264 Table 9-4(a), Inter column, indexed by the Exp-Golomb codeNum.
const avc_inter_patterns = [0, 16, 1, 2, 4, 8, 32, 3, 5, 10, 12, 15, 47, 7, 11, 13, 14, 6, 9, 31,
	35, 37, 42, 44, 33, 34, 36, 40, 39, 43, 45, 46, 17, 18, 20, 24, 19, 21, 26, 28, 23, 27, 29,
	30, 22, 25, 38, 41]!

// One bit per 8x8 group with any coded coefficient in this plane. Chroma
// DC levels have their own syntax and do not count towards CAVLC AC contexts.
fn (mut plane AvcPlane) add_inter_residual(mut r Bits, x int, y int, groups int,
	dc [16]int, qp int) !int {
	blocks := plane.edge / 4
	stride := plane.stride / 4
	luma := plane.edge == 16
	capacity := if luma { 16 } else { 15 }
	mut nonzero := 0
	for index in 0 .. blocks * blocks {
		bx, by := avc_block_position(index, blocks)
		col := x * blocks + bx
		row := y * blocks + by
		group := 1 << (index / 4)
		coeffs := if groups & group != 0 {
			context := avc_coefficient_context(plane.counts, col, row, stride)
			avc_residual(mut r, capacity, context)!
		} else {
			AvcCoefficients{}
		}
		plane.counts[row * stride + col] = coeffs.count
		if coeffs.count != 0 {
			nonzero |= group
		}
		scaled_dc := if luma { avc_scale4(coeffs.values[0], qp, 0)! } else { dc[by * blocks + bx] }
		if coeffs.count == 0 && scaled_dc == 0 {
			continue
		}
		plane.add_residual_block(col, row, coeffs.values, scaled_dc, qp)!
	}
	return nonzero
}

// 8.5 and 8.5.14. Prediction has already been written into the plane.
fn (mut plane AvcPlane) add_residual_block(col int, row int, coeffs [16]int, scaled_dc int,
	qp int) ! {
	residual := avc_inverse_residual(coeffs, scaled_dc, qp)!
	for dy in 0 .. 4 {
		start := (row * 4 + dy) * plane.stride + col * 4
		for dx in 0 .. 4 {
			index := start + dx
			plane.pixels[index] = u8(avc_clip(int(plane.pixels[index]) + residual[dy * 4 + dx],
				255))
		}
	}
}

fn avc_inter_residual(mut r Bits, x int, y int, qp int, chroma_offset int,
	mut luma AvcPlane, mut cb AvcPlane, mut cr AvcPlane) !int {
	code := r.ue()!
	if code >= u32(avc_inter_patterns.len) {
		return error('invalid AVC P coded block pattern')
	}
	pattern := avc_inter_patterns[code]
	if pattern == 0 {
		return qp
	}
	next_qp := avc_read_qp_delta(mut r, qp)!
	luma_groups := pattern & 15
	if luma_groups != 0 {
		nonzero := luma.add_inter_residual(mut r, x, y, luma_groups, [16]int{}, next_qp)!
		if nonzero != luma_groups {
			return error('AVC P coded luma group has no nonzero coefficients')
		}
	}
	chroma_pattern := pattern >> 4
	if chroma_pattern != 0 {
		cb_coeffs := avc_residual(mut r, 4, -1)!
		cr_coeffs := avc_residual(mut r, 4, -1)!
		if chroma_pattern == 1 && cb_coeffs.count == 0 && cr_coeffs.count == 0 {
			return error('AVC P coded chroma DC has no nonzero coefficients')
		}
		chroma_qp := avc_chroma_qp(next_qp, chroma_offset)
		cb_dc := avc_chroma_dc(cb_coeffs.values, chroma_qp)!
		cr_dc := avc_chroma_dc(cr_coeffs.values, chroma_qp)!
		groups := if chroma_pattern == 2 { 1 } else { 0 }
		cb_nonzero := cb.add_inter_residual(mut r, x, y, groups, cb_dc, chroma_qp)!
		cr_nonzero := cr.add_inter_residual(mut r, x, y, groups, cr_dc, chroma_qp)!
		if chroma_pattern == 2 && cb_nonzero == 0 && cr_nonzero == 0 {
			return error('AVC P coded chroma AC has no nonzero coefficients')
		}
	}
	return next_qp
}
