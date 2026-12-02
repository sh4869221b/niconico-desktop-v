module media

// 8.4.1.2.1–2. With direct_8x8_inference_flag=1 the progressive
// co-located 4x4 indices are 0, 5, 10, 15 (the four outer corners).
// Keep only the predicate used by spatial direct. Indices belong to
// the co-located P slice's own list, and motion is after prediction.
fn avc_colocated_zero_masks(l0 AvcMotionGrid, l1 AvcMotionGrid, mb_width int, mb_height int) []u8 {
	mut masks := []u8{len: mb_width * mb_height}
	for pos in 0 .. masks.len {
		x := (pos % mb_width) * 4
		y := (pos / mb_width) * 4
		for region in 0 .. 4 {
			col_x := x + 3 * (region % 2)
			col_y := y + 3 * (region / 2)
			left := l0.at(col_x, col_y)
			cell := if left.ready && !left.intra { left } else { l1.at(col_x, col_y) }
			if cell.has_ref(0) && cell.vector.x >= -1 && cell.vector.x <= 1 && cell.vector.y >= -1
				&& cell.vector.y <= 1 {
				masks[pos] |= u8(1 << region)
			}
		}
	}
	return masks
}

struct AvcBPrediction {
	mode    AvcCabacBMode
	vectors [2]AvcMotion
}

// 8.4.1.2.2. The one active ref in each list reduces MinPositive
// to a test for any available neighbour using that list. Use the
// whole 16x16 geometry for ABC(D), before writing any 8x8 region.
fn avc_b_spatial_prediction(part AvcPartition, motion [2]AvcMotionGrid) AvcBPrediction {
	mut used := [2]bool{}
	mut vectors := [2]AvcMotion{}
	for list in 0 .. 2 {
		a, b, c := motion[list].neighbors(part)
		used[list] = a.has_ref(0) || b.has_ref(0) || c.has_ref(0)
		if used[list] {
			vectors[list] = avc_motion_default(a, b, c, 0)
		}
	}
	// If neither list is available, both inferred ref indices become 0
	// and both vectors remain zero (directZeroPredictionFlag).
	mode := if used[0] == used[1] {
		AvcCabacBMode.bi
	} else if used[0] {
		AvcCabacBMode.l0
	} else {
		AvcCabacBMode.l1
	}
	return AvcBPrediction{mode, vectors}
}

fn (prediction AvcBPrediction) region_vectors(colocated u8, region int) [2]AvcMotion {
	mut vectors := prediction.vectors
	// Both active indices, where used, are 0 in this subset.
	if colocated & u8(1 << region) != 0 {
		vectors = [2]AvcMotion{}
	}
	return vectors
}

fn avc_b_direct_colocated(slice AvcBSliceHeader, sps Sps, reference AvcReference, pos int) !u8 {
	if !slice.spatial_direct {
		return error('High AVC CABAC B temporal direct is unsupported at macroblock ${pos}')
	}
	if !sps.direct_8x8 {
		return error('High AVC CABAC B direct requires 8x8 inference at macroblock ${pos}')
	}
	masks := reference.col_zero[slice.reference_slots[1]]
	if masks.len != sps.mb_width * sps.mb_height {
		return error('High AVC CABAC B spatial direct needs validated co-located P metadata')
	}
	return masks[pos]
}
