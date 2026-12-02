module media

// H.264 Table 9-4(a), Intra_4x4 column, indexed by Exp-Golomb codeNum.
const avc_intra4_patterns = [47, 31, 15, 0, 23, 27, 29, 30, 7, 11, 13, 14, 39, 43, 45, 46, 16,
	3, 5, 10, 12, 19, 21, 26, 28, 35, 37, 42, 44, 1, 2, 4, 8, 17, 18, 20, 24, 6, 9, 22, 25, 32,
	33, 34, 36, 40, 38, 41]!
const avc_intra4_dc = u8(2)

struct AvcIntra4Edges {
	top      [8]int
	left     [8]int
	corner   int
	has_top  bool
	has_left bool
}

// H.264 8.3.1.1. For Intra16x16 or I_PCM, the stored neighbor mode is DC.
fn avc_predicted_mode4(modes []u8, x int, y int, stride int) u8 {
	if x > 0 && y > 0 {
		left := modes[y * stride + x - 1]
		top := modes[(y - 1) * stride + x]
		return if left < top { left } else { top }
	}
	return avc_intra4_dc
}

fn avc_mode4(mut r Bits, modes []u8, x int, y int, stride int) !u8 {
	predicted := avc_predicted_mode4(modes, x, y, stride)
	if r.read(1)! != 0 {
		return predicted
	}
	remainder := u8(r.read(3)!)
	return if remainder < predicted { remainder } else { remainder + 1 }
}

// H.264 8.3.1.2. With one raster-ordered slice, the block above-right is
// unavailable across the right edge, in the next same-row macroblock, or
// in the still unconstructed 8x8 group above-right of block 3 or 11.
fn avc_edges4(pixels []u8, x int, y int, stride int, index int) AvcIntra4Edges {
	has_top := y > 0
	has_left := x > 0
	mut top := [8]int{}
	mut left := [8]int{}
	for i in 0 .. 4 {
		if has_top {
			top[i] = int(pixels[(y - 1) * stride + x + i])
		}
		if has_left {
			left[i] = int(pixels[(y + i) * stride + x - 1])
		}
	}
	has_top_right := has_top && x + 4 < stride && index !in [3, 11] && (x % 16 != 12 || y % 16 == 0)
	for i in 4 .. 8 {
		top[i] = if has_top_right { int(pixels[(y - 1) * stride + x + i]) } else { top[3] }
		// Horizontal-Up repeats the last left sample past the bottom of the block.
		left[i] = left[3]
	}
	corner := if has_top && has_left { int(pixels[(y - 1) * stride + x - 1]) } else { 0 }
	return AvcIntra4Edges{
		top:      top
		left:     left
		corner:   corner
		has_top:  has_top
		has_left: has_left
	}
}

fn (e AvcIntra4Edges) reference(offset int) int {
	return if offset > 0 {
		e.top[offset - 1]
	} else if offset < 0 {
		e.left[-offset - 1]
	} else {
		e.corner
	}
}

fn avc_filter4(a int, b int, c int) int {
	return (a + 2 * b + c + 2) >> 2
}

// Vertical-Right and its transpose, Horizontal-Down. Reference offsets
// increase along the prediction edge and decrease along the other edge.
fn avc_predict4_right(edges AvcIntra4Edges, x int, y int, direction int) int {
	z := 2 * x - y
	if z >= 0 {
		k := x - (y >> 1)
		a := edges.reference(direction * k)
		b := edges.reference(direction * (k + 1))
		return if z % 2 == 0 {
			(a + b + 1) >> 1
		} else {
			avc_filter4(edges.reference(direction * (k - 1)), a, b)
		}
	}
	k := if z == -1 { 0 } else { 1 - y }
	return avc_filter4(edges.reference(direction * (k - 1)), edges.reference(direction * k),
		edges.reference(direction * (k + 1)))
}

// Vertical-Left and its transpose, Horizontal-Up.
fn avc_predict4_left(edge [8]int, x int, y int) int {
	k := x + (y >> 1)
	return if y % 2 == 0 {
		(edge[k] + edge[k + 1] + 1) >> 1
	} else {
		avc_filter4(edge[k], edge[k + 1], edge[k + 2])
	}
}

// Mode numbers are the values from H.264 Table 8-2.
fn avc_predict4(edges AvcIntra4Edges, mode u8) ![16]int {
	if mode > 8 {
		return error('invalid AVC Intra_4x4 prediction mode')
	}
	require_top := mode in [u8(0), 3, 4, 5, 6, 7]
	require_left := mode in [u8(1), 4, 5, 6, 8]
	if (require_top && !edges.has_top) || (require_left && !edges.has_left) {
		return error('AVC Intra_4x4 prediction uses an unavailable edge')
	}
	mut dc := 128
	if mode == avc_intra4_dc {
		mut sum := 0
		mut count := 0
		if edges.has_top {
			for i in 0 .. 4 {
				sum += edges.top[i]
			}
			count += 4
		}
		if edges.has_left {
			for i in 0 .. 4 {
				sum += edges.left[i]
			}
			count += 4
		}
		if count != 0 {
			dc = (sum + count / 2) / count
		}
	}
	mut prediction := [16]int{}
	for y in 0 .. 4 {
		for x in 0 .. 4 {
			prediction[y * 4 + x] = match mode {
				0 {
					edges.top[x]
				} // Vertical
				1 {
					edges.left[y]
				} // Horizontal
				2 {
					dc
				}
				3 { // Diagonal Down-Left
					k := x + y
					avc_filter4(edges.top[k], edges.top[k + 1], edges.top[if k == 6 {
						7
					} else {
						k + 2
					}])
				}
				4 { // Diagonal Down-Right
					k := x - y
					avc_filter4(edges.reference(k - 1), edges.reference(k), edges.reference(k + 1))
				}
				5 {
					avc_predict4_right(edges, x, y, 1)
				}
				6 {
					avc_predict4_right(edges, y, x, -1)
				}
				7 {
					avc_predict4_left(edges.top, x, y)
				}
				else {
					avc_predict4_left(edges.left, y, x)
				}
			}
		}
	}
	return prediction
}

fn (mut luma AvcPlane) write_intra4(bx int, by int, index int, mode u8, coeffs AvcCoefficients, qp int) ! {
	pred := avc_predict4(avc_edges4(luma.pixels, bx * 4, by * 4, luma.stride, index),
		mode)!
	// Intra_4x4 scales DC as part of the 4x4 residual.
	dc := avc_scale4(coeffs.values[0], qp, 0)!
	residual := avc_inverse_residual(coeffs.values, dc, qp)!
	for row in 0 .. 4 {
		for col in 0 .. 4 {
			i := row * 4 + col
			luma.pixels[(by * 4 + row) * luma.stride + bx * 4 + col] = u8(avc_clip(pred[i] +
				residual[i], 255))
		}
	}
}

fn avc_intra4(mut r Bits, mb_x int, mb_y int, chroma_offset int, qp int, mut modes []u8,
	mut luma AvcPlane, mut cb AvcPlane, mut cr AvcPlane) !int {
	stride := luma.stride / 4
	for index in 0 .. 16 {
		x, y := avc_block_position(index, 4)
		bx := mb_x * 4 + x
		by := mb_y * 4 + y
		modes[by * stride + bx] = avc_mode4(mut r, modes, bx, by, stride)!
	}
	chroma_pred := avc_chroma_prediction(mut r)!
	code := r.ue()!
	if code >= u32(avc_intra4_patterns.len) {
		return error('invalid AVC Intra_4x4 coded block pattern')
	}
	pattern := avc_intra4_patterns[code]
	next_qp := if pattern != 0 { avc_read_qp_delta(mut r, qp)! } else { qp }
	for index in 0 .. 16 {
		x, y := avc_block_position(index, 4)
		bx := mb_x * 4 + x
		by := mb_y * 4 + y
		pos := by * stride + bx
		coeffs := if pattern & (1 << (index / 4)) != 0 {
			context := avc_coefficient_context(luma.counts, bx, by, stride)
			avc_residual(mut r, 16, context)!
		} else {
			AvcCoefficients{}
		}
		luma.counts[pos] = coeffs.count
		luma.write_intra4(bx, by, index, modes[pos], coeffs, next_qp)!
	}
	avc_decode_chroma(mut r, mb_x, mb_y, chroma_pred, pattern >> 4, next_qp, chroma_offset, mut
		cb, mut cr)!
	return next_qp
}
