module media

const avc_norm4 = [[10, 16, 13]!, [11, 18, 14]!, [13, 20, 16]!,
	[14, 23, 18]!, [16, 25, 20]!, [18, 29, 23]!]!
const avc_chroma_qp_high = [29, 30, 31, 32, 32, 33, 34, 34, 35, 35, 36, 36, 37, 37, 37, 38, 38,
	38, 39, 39, 39, 39]!
const max_avc_intra_macroblocks = 512

fn avc_clip(value int, upper int) int {
	return if value < 0 {
		0
	} else if value > upper {
		upper
	} else {
		value
	}
}

fn avc_checked_transform(value i64) !int {
	if value < -32768 || value > 32767 {
		return error('AVC transform coefficient exceeds 8-bit profile range')
	}
	return int(value)
}

fn avc_checked_row(row [4]int) ![4]int {
	for value in row {
		avc_checked_transform(i64(value))!
	}
	return row
}

fn avc_hadamard_row(a int, b int, c int, d int) [4]int {
	return [a + b + c + d, a + b - c - d, a - b - c + d, a - b + c - d]!
}

// H.264 8.5.10 and 8.5.11. In Baseline the flat scaling lists have weight 16.
fn avc_luma_dc(coeffs [16]int, qp int) ![16]int {
	mut rows := [16]int{}
	mut output := [16]int{}
	for y in 0 .. 4 {
		pos := y * 4
		row := avc_hadamard_row(coeffs[pos], coeffs[pos + 1], coeffs[pos + 2], coeffs[pos + 3])
		for x in 0 .. 4 {
			rows[pos + x] = row[x]
		}
	}
	scale := i64(16 * avc_norm4[qp % 6][0] * (1 << (qp / 6)))
	for x in 0 .. 4 {
		col := avc_hadamard_row(rows[x], rows[x + 4], rows[x + 8], rows[x + 12])
		for y in 0 .. 4 {
			avc_checked_transform(i64(col[y]))!
			output[y * 4 + x] = avc_checked_transform((i64(col[y]) * scale + 32) >> 6)!
		}
	}
	return output
}

fn avc_chroma_dc(coeffs [16]int, qp int) ![16]int {
	a, b, c, d := coeffs[0], coeffs[1], coeffs[2], coeffs[3]
	values := [a + b + c + d, a - b + c - d, a + b - c - d, a - b - c + d]!
	scale := i64(16 * avc_norm4[qp % 6][0] * (1 << (qp / 6)))
	mut out := [16]int{}
	for index, v in values {
		avc_checked_transform(i64(v))!
		out[index] = avc_checked_transform((i64(v) * scale) >> 5)!
	}
	return out
}

fn avc_inverse_row(a int, b int, c int, d int) ![4]int {
	e := avc_checked_row([a + c, a - c, (b >> 1) - d, b + (d >> 1)]!)!
	return avc_checked_row([e[0] + e[3], e[1] + e[2], e[1] - e[2], e[0] - e[3]]!)!
}

fn avc_scale4(coefficient int, qp int, index int) !int {
	parity := ((index / 4) & 1) + (index & 1)
	factor := avc_norm4[qp % 6][[0, 2, 1]![parity]]
	return avc_checked_transform(i64(coefficient) * factor * (1 << (qp / 6)))
}

// H.264 8.5.12. DC has already been scaled by the component's DC transform.
fn avc_inverse_residual(coeffs [16]int, dc int, qp int) ![16]int {
	mut scaled := [16]int{}
	scaled[0] = dc
	mut has_ac := false
	for i in 1 .. 16 {
		if coeffs[i] != 0 {
			scaled[i] = avc_scale4(coeffs[i], qp, i)!
			has_ac = true
		}
	}
	if !has_ac {
		// With only DC, both integer passes exactly propagate dc to all 16
		// outputs. Keep the intermediate and pre-rounding range checks.
		avc_checked_transform(i64(dc))!
		if dc > 32735 {
			return error('AVC residual exceeds 8-bit profile range')
		}
		return [16]int{init: (dc + 32) >> 6}
	}
	mut rows := [16]int{}
	mut output := [16]int{}
	for y in 0 .. 4 {
		pos := y * 4
		row := avc_inverse_row(scaled[pos], scaled[pos + 1], scaled[pos + 2], scaled[pos + 3])!
		for x in 0 .. 4 {
			rows[pos + x] = row[x]
		}
	}
	for x in 0 .. 4 {
		col := avc_inverse_row(rows[x], rows[x + 4], rows[x + 8], rows[x + 12])!
		for y in 0 .. 4 {
			if col[y] > 32735 {
				return error('AVC residual exceeds 8-bit profile range')
			}
			output[y * 4 + x] = (col[y] + 32) >> 6
		}
	}
	return output
}

enum AvcPrediction {
	vertical
	horizontal
	dc
	plane
}

struct AvcPredictionEdges {
	top  [16]int
	left [16]int
}

fn avc_mean_edges(edges AvcPredictionEdges, x int, y int, count int, use_top bool, use_left bool) int {
	mut sum := 0
	mut samples := 0
	if use_top {
		for i in x .. x + count {
			sum += edges.top[i]
		}
		samples += count
	}
	if use_left {
		for i in y .. y + count {
			sum += edges.left[i]
		}
		samples += count
	}
	return if samples > 0 { (sum + samples / 2) / samples } else { 128 }
}

// H.264 8.3.3 and 8.3.4. The single raster-order slice makes a whole edge
// available exactly when that edge is inside the picture.
fn avc_predict(pixels []u8, x int, y int, stride int, edge int, mode AvcPrediction) ![256]int {
	use_top := y > 0
	use_left := x > 0
	if (mode == .vertical && !use_top) || (mode == .horizontal && !use_left)
		|| (mode == .plane && (!use_top || !use_left)) {
		return error('AVC intra prediction uses an unavailable edge')
	}
	mut top := [16]int{}
	mut left := [16]int{}
	for i in 0 .. edge {
		if use_top {
			top[i] = int(pixels[(y - 1) * stride + x + i])
		}
		if use_left {
			left[i] = int(pixels[(y + i) * stride + x - 1])
		}
	}
	edges := AvcPredictionEdges{
		top:  top
		left: left
	}
	mut dc := [4]int{}
	if mode == .dc {
		if edge == 16 {
			dc[0] = avc_mean_edges(edges, 0, 0, 16, use_top, use_left)
		} else {
			dc[0] = avc_mean_edges(edges, 0, 0, 4, use_top, use_left)
			dc[1] = avc_mean_edges(edges, 4, 0, 4, use_top, use_left && !use_top)
			dc[2] = avc_mean_edges(edges, 0, 4, 4, use_top && !use_left, use_left)
			dc[3] = avc_mean_edges(edges, 4, 4, 4, use_top, use_left)
		}
	}
	mut plane_a := 0
	mut plane_b := 0
	mut plane_c := 0
	center := edge / 2 - 1
	if mode == .plane {
		upper_left := int(pixels[(y - 1) * stride + x - 1])
		mut grad_x := 0
		mut grad_y := 0
		for i in 1 .. edge / 2 + 1 {
			earlier_x := if i <= center { top[center - i] } else { upper_left }
			earlier_y := if i <= center { left[center - i] } else { upper_left }
			grad_x += i * (top[center + i] - earlier_x)
			grad_y += i * (left[center + i] - earlier_y)
		}
		plane_a = 16 * (top[edge - 1] + left[edge - 1])
		plane_b = if edge == 16 { (5 * grad_x + 32) >> 6 } else { (17 * grad_x + 16) >> 5 }
		plane_c = if edge == 16 { (5 * grad_y + 32) >> 6 } else { (17 * grad_y + 16) >> 5 }
	}
	mut pred := [256]int{}
	for row in 0 .. edge {
		for col in 0 .. edge {
			pred[row * edge + col] = match mode {
				.vertical {
					top[col]
				}
				.horizontal {
					left[row]
				}
				.dc {
					if edge == 16 { dc[0] } else { dc[(row / 4) * 2 + col / 4] }
				}
				.plane {
					avc_clip((plane_a + plane_b * (col - center) + plane_c * (row - center) + 16) >> 5,
						255)
				}
			}
		}
	}
	return pred
}

fn avc_write_intra(mut pixels []u8, prediction [256]int, residual [16]int, edge int, stride int,
	mb_x int, mb_y int, blk_x int, blk_y int) {
	for row in 0 .. 4 {
		pred_index := (blk_y * 4 + row) * edge + blk_x * 4
		pos := (mb_y * edge + blk_y * 4 + row) * stride + mb_x * edge + blk_x * 4
		for col in 0 .. 4 {
			pixels[pos + col] = u8(avc_clip(prediction[pred_index + col] + residual[row * 4 + col],
				255))
		}
	}
}

struct AvcPlane {
	stride int
	edge   int
mut:
	pixels []u8
	counts []u8 // Coefficient counts in raster 4x4 order.
}

fn avc_plane(width int, height int, edge int) AvcPlane {
	stride := width * edge
	size := stride * height * edge
	return AvcPlane{
		stride: stride
		edge:   edge
		pixels: []u8{len: size}
		counts: []u8{len: size / 16}
	}
}

fn (mut p AvcPlane) decode_pcm(mut r Bits, x int, y int) {
	pcm_plane(mut r, mut p.pixels, x, y, p.edge, p.stride)
	blocks := p.edge / 4
	for by in 0 .. blocks {
		for bx in 0 .. blocks {
			p.counts[(y * blocks + by) * (p.stride / 4) + x * blocks + bx] = 16
		}
	}
}

// 6.4.3 and 6.4.7. Four 4x4 blocks per 8x8 group in raster order.
fn avc_block_position(index int, blocks int) (int, int) {
	if blocks == 2 {
		return index % 2, index / 2
	}
	return (index % 2) + 2 * ((index / 4) % 2), ((index / 2) % 2) + 2 * (index / 8)
}

fn (mut p AvcPlane) decode_intra(mut r Bits, x int, y int, mode AvcPrediction, dc [16]int,
	qp int, has_ac bool) ! {
	pred := avc_predict(p.pixels, x * p.edge, y * p.edge, p.stride, p.edge, mode)!
	blocks := p.edge / 4
	count_stride := p.stride / 4
	for index in 0 .. blocks * blocks {
		bx, by := avc_block_position(index, blocks)
		cx := x * blocks + bx
		cy := y * blocks + by
		coeffs := if has_ac {
			context := avc_coefficient_context(p.counts, cx, cy, count_stride)
			avc_residual(mut r, 15, context)!
		} else {
			AvcCoefficients{}
		}
		p.counts[cy * count_stride + cx] = coeffs.count
		residual := avc_inverse_residual(coeffs.values, dc[by * blocks + bx], qp)!
		avc_write_intra(mut p.pixels, pred, residual, p.edge, p.stride, x, y, bx, by)
	}
}

fn avc_chroma_prediction(mut r Bits) !AvcPrediction {
	mode := r.ue()!
	if mode > 3 {
		return error('invalid AVC chroma prediction mode')
	}
	return [AvcPrediction.dc, .horizontal, .vertical, .plane]![mode]
}

fn avc_read_qp_delta(mut r Bits, qp int) !int {
	delta := r.se()!
	if delta < -26 || delta > 25 {
		return error('invalid AVC macroblock QP delta')
	}
	return avc_qp_after_delta(qp, delta)
}

// H.264 Eq. 7-39 for 8-bit luma and a validated delta in [-26, 25].
fn avc_qp_after_delta(qp int, delta int) int {
	return (qp + delta + 52) % 52
}

fn avc_chroma_qp(luma_qp int, chroma_offset int) int {
	index := avc_clip(luma_qp + chroma_offset, 51)
	return if index < 30 { index } else { avc_chroma_qp_high[index - 30] }
}

fn avc_decode_chroma(mut r Bits, x int, y int, pred AvcPrediction, pattern int, qp int,
	chroma_offset int, mut cb AvcPlane, mut cr AvcPlane) ! {
	chroma_qp := avc_chroma_qp(qp, chroma_offset)
	mut cb_dc := [16]int{}
	mut cr_dc := [16]int{}
	if pattern > 0 {
		cb_coeffs := avc_residual(mut r, 4, -1)!
		cr_coeffs := avc_residual(mut r, 4, -1)!
		cb_dc = avc_chroma_dc(cb_coeffs.values, chroma_qp)!
		cr_dc = avc_chroma_dc(cr_coeffs.values, chroma_qp)!
	}
	cb.decode_intra(mut r, x, y, pred, cb_dc, chroma_qp, pattern == 2)!
	cr.decode_intra(mut r, x, y, pred, cr_dc, chroma_qp, pattern == 2)!
}

fn avc_intra16(mut r Bits, mb_type u32, x int, y int, chroma_offset int, qp int,
	mut luma AvcPlane, mut cb AvcPlane, mut cr AvcPlane) !int {
	// Table 7-11 orders the flags by prediction mode, chroma pattern, then luma pattern.
	mode_index := int(mb_type) - 1
	luma_mode := [AvcPrediction.vertical, .horizontal, .dc, .plane]![mode_index % 4]
	chroma_pattern := (mode_index / 4) % 3
	chroma_pred := avc_chroma_prediction(mut r)!
	next_qp := avc_read_qp_delta(mut r, qp)!
	luma_context := avc_coefficient_context(luma.counts, x * 4, y * 4, luma.stride / 4)
	luma_coeffs := avc_residual(mut r, 16, luma_context)!
	luma_dc := avc_luma_dc(luma_coeffs.values, next_qp)!
	luma.decode_intra(mut r, x, y, luma_mode, luma_dc, next_qp, mode_index >= 12)!
	avc_decode_chroma(mut r, x, y, chroma_pred, chroma_pattern, next_qp, chroma_offset, mut
		cb, mut cr)!
	return next_qp
}
