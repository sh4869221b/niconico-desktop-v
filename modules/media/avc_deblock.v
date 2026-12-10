module media

// ITU-T H.264 (08/2024), Tables 8-16 and 8-17 for 8-bit samples.
const avc_deblock_alpha = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 4, 5, 6, 7, 8, 9,
	10, 12, 13, 15, 17, 20, 22, 25, 28, 32, 36, 40, 45, 50, 56, 63, 71, 80, 90, 101, 113, 127,
	144, 162, 182, 203, 226, 255, 255]!
const avc_deblock_beta = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 2, 2, 3, 3, 3, 3,
	4, 4, 4, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14, 14, 15, 15, 16, 16, 17,
	17, 18, 18]!
const avc_deblock_tc1 = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5, 6, 6, 7, 8, 9, 10, 11, 13]!
const avc_deblock_tc2 = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 4, 4, 5, 5, 6, 7, 8, 8, 10, 11, 12, 13, 15, 17]!
const avc_deblock_tc3 = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5, 6, 6, 7, 8, 9, 10, 11, 13, 14, 16, 18, 20, 23, 25]!

struct AvcDeblock {
	enabled  bool
	offset_a int
	offset_b int
}

// 7.4.3. In a single slice idc=2 filters the same edges as idc=0.
fn avc_deblock_header(mut r Bits, present bool) !AvcDeblock {
	if !present {
		return AvcDeblock{
			enabled: true
		}
	}
	idc := r.ue()!
	if idc == 1 {
		return AvcDeblock{}
	}
	if idc > 2 {
		return error('invalid AVC disable_deblocking_filter_idc')
	}
	alpha_div2 := r.se()!
	beta_div2 := r.se()!
	if alpha_div2 < -6 || alpha_div2 > 6 || beta_div2 < -6 || beta_div2 > 6 {
		return error('invalid AVC deblocking offsets')
	}
	return AvcDeblock{
		enabled:  true
		offset_a: 2 * alpha_div2
		offset_b: 2 * beta_div2
	}
}

fn avc_abs_diff(a int, b int) int {
	return if a >= b { a - b } else { b - a }
}

fn avc_clip_delta(value int, limit int) int {
	return avc_clip(value + limit, 2 * limit) - limit
}

// 8.7.2.4. Calculate both sides from the input samples before either is written.
fn avc_deblock_strong_side(p [4]int, q [4]int, extend bool) [3]int {
	if extend {
		return [
			(p[2] + 2 * p[1] + 2 * p[0] + 2 * q[0] + q[1] + 4) >> 3,
			(p[2] + p[1] + p[0] + q[0] + 2) >> 2,
			(2 * p[3] + 3 * p[2] + p[1] + p[0] + q[0] + 4) >> 3,
		]!
	}
	return [(2 * p[1] + p[0] + q[1] + 2) >> 2, p[1], p[2]]!
}

fn avc_deblock_line(mut pixels []u8, q0 int, step int, alpha int, beta int, tc0 int,
	strong bool, chroma bool) {
	p := [int(pixels[q0 - step]), int(pixels[q0 - 2 * step]), int(pixels[q0 - 3 * step]),
		int(pixels[q0 - 4 * step])]!
	q := [int(pixels[q0]), int(pixels[q0 + step]), int(pixels[q0 + 2 * step]),
		int(pixels[q0 + 3 * step])]!
	across := avc_abs_diff(p[0], q[0])
	if across >= alpha || avc_abs_diff(p[1], p[0]) >= beta || avc_abs_diff(q[1], q[0]) >= beta {
		return
	}
	near_p := avc_abs_diff(p[2], p[0]) < beta
	near_q := avc_abs_diff(q[2], q[0]) < beta
	if strong {
		extend := !chroma && across < ((alpha >> 2) + 2)
		left := avc_deblock_strong_side(p, q, extend && near_p)
		right := avc_deblock_strong_side(q, p, extend && near_q)
		for i in 0 .. 3 {
			pixels[q0 - (i + 1) * step] = u8(left[i])
			pixels[q0 + i * step] = u8(right[i])
		}
		return
	}

	// 8.7.2.3. Only luma can also update p1/q1.
	mut tc := tc0
	if chroma {
		tc++
	} else {
		mean := (p[0] + q[0] + 1) >> 1
		if near_p {
			tc++
			pixels[q0 - 2 * step] = u8(p[1] + avc_clip_delta((p[2] + mean - 2 * p[1]) >> 1, tc0))
		}
		if near_q {
			tc++
			pixels[q0 + step] = u8(q[1] + avc_clip_delta((q[2] + mean - 2 * q[1]) >> 1, tc0))
		}
	}
	delta := avc_clip_delta((4 * (q[0] - p[0]) + p[1] - q[1] + 4) >> 3, tc)
	pixels[q0 - step] = u8(avc_clip(p[0] + delta, 255))
	pixels[q0] = u8(avc_clip(q[0] - delta, 255))
}

fn (filter AvcDeblock) edge(mut pixels []u8, start int, across int, along int, length int,
	qp_p int, qp_q int, strength int, chroma bool) {
	if strength == 0 {
		return
	}
	average := (qp_p + qp_q + 1) >> 1
	index_a := avc_clip(average + filter.offset_a, 51)
	index_b := avc_clip(average + filter.offset_b, 51)
	alpha := avc_deblock_alpha[index_a]
	beta := avc_deblock_beta[index_b]
	if alpha == 0 || beta == 0 {
		return
	}
	tc0 := match strength {
		1 { avc_deblock_tc1[index_a] }
		2 { avc_deblock_tc2[index_a] }
		3 { avc_deblock_tc3[index_a] }
		else { 0 } // The strong filter for bS=4 does not use tC0.
	}
	for i in 0 .. length {
		avc_deblock_line(mut pixels, start + along * i, across, alpha, beta, tc0, strength == 4,
			chroma)
	}
}

struct AvcDeblockPicture {
	width        int // Macroblocks.
	height       int
	qps          []u8
	transform8x8 []bool
	intra_mbs    []bool
	luma_counts  []u8
	motion_cells []AvcMotionCell // One per luma 4x4 block. Empty for all-intra.
	motion_l1    []AvcMotionCell // Only for B with disjoint default lists.
	p_ref_slots  []u8            // P list positions mapped to physical DPB slots.
}

// 8.7.2.1. Only luma coefficients set bS=2. B admits only disjoint
// default lists, so each logical index uniquely identifies a picture.
fn (picture &AvcDeblockPicture) strength(mb_p int, mb_q int, block_p int, block_q int) int {
	if picture.motion_cells.len == 0
		|| (picture.intra_mbs.len != 0 && (picture.intra_mbs[mb_p] || picture.intra_mbs[mb_q])) {
		return if mb_p == mb_q { 3 } else { 4 }
	}
	if picture.luma_counts[block_p] != 0 || picture.luma_counts[block_q] != 0 {
		return 2
	}
	p := picture.motion_cells[block_p]
	q := picture.motion_cells[block_q]
	if picture.motion_l1.len != 0 {
		return int(avc_b_filter_motion_changed(p, q)
			|| avc_b_filter_motion_changed(picture.motion_l1[block_p], picture.motion_l1[block_q]))
	}
	different_picture := if picture.p_ref_slots.len != 0 {
		picture.p_ref_slots[p.ref_idx] != picture.p_ref_slots[q.ref_idx]
	} else {
		p.ref_idx != q.ref_idx
	}
	return int(different_picture || avc_filter_mv_changed(p.vector, q.vector))
}

fn avc_filter_mv_changed(p AvcMotion, q AvcMotion) bool {
	return avc_abs_diff(p.x, q.x) >= 4 || avc_abs_diff(p.y, q.y) >= 4
}

fn avc_b_filter_motion_changed(p AvcMotionCell, q AvcMotionCell) bool {
	p_used := p.ready && !p.intra
	q_used := q.ready && !q.intra
	return p_used != q_used
		|| (p_used && (p.ref_idx != q.ref_idx || avc_filter_mv_changed(p.vector, q.vector)))
}

// 8.7. Process macroblocks in raster order, vertical before horizontal.
// Cb and Cr are independent 4:2:0 planes with the same stride. Their edges
// at 0 and 4 correspond to luma edges 0 and 8, and share its boundary strengths.
fn (filter AvcDeblock) planes(mut luma AvcPlane, mut cb AvcPlane, mut cr AvcPlane,
	picture &AvcDeblockPicture, chroma_offset int) {
	luma_stride := luma.stride
	chroma_stride := cb.stride
	block_stride := picture.width * 4
	for y in 0 .. picture.height {
		for x in 0 .. picture.width {
			mb := y * picture.width + x
			luma_base := y * 16 * luma_stride + x * 16
			chroma_base := y * 8 * chroma_stride + x * 8
			block_base := y * 4 * block_stride + x * 4
			qpy := int(picture.qps[mb])
			qpc := avc_chroma_qp(qpy, chroma_offset)
			transform8x8 := picture.transform8x8.len != 0 && picture.transform8x8[mb]
			for direction in 0 .. 2 {
				vertical := direction == 0
				luma_across, luma_along := if vertical { 1, luma_stride } else { luma_stride, 1 }
				chroma_across, chroma_along := if vertical {
					1, chroma_stride
				} else {
					chroma_stride, 1
				}
				block_across, block_along := if vertical {
					1, block_stride
				} else {
					block_stride, 1
				}
				mb_across := if vertical { 1 } else { picture.width }
				neighbor := if vertical { x > 0 } else { y > 0 }
				first := if neighbor { 0 } else { 1 }
				for edge in first .. 4 {
					chroma_edge := edge % 2 == 0
					// 8.7.1: 8x8 luma transforms have no internal edge at 4 or 12.
					if !chroma_edge && transform8x8 {
						continue
					}
					mb_p := if edge == 0 { mb - mb_across } else { mb }
					prev_qpy := if edge == 0 { int(picture.qps[mb_p]) } else { qpy }
					prev_qpc := if edge == 0 { avc_chroma_qp(prev_qpy, chroma_offset) } else { qpc }
					for segment in 0 .. 4 {
						block_q := block_base + edge * block_across + segment * block_along
						strength := picture.strength(mb_p, mb, block_q - block_across, block_q)
						luma_start := luma_base + 4 * (edge * luma_across + segment * luma_along)
						filter.edge(mut luma.pixels, luma_start, luma_across, luma_along,
							4, prev_qpy, qpy, strength, false)
						if chroma_edge {
							chroma_start := chroma_base + 2 * (edge * chroma_across + segment * chroma_along)
							filter.edge(mut cb.pixels, chroma_start, chroma_across, chroma_along,
								2, prev_qpc, qpc, strength, true)
							filter.edge(mut cr.pixels, chroma_start, chroma_across, chroma_along,
								2, prev_qpc, qpc, strength, true)
						}
					}
				}
			}
		}
	}
}
