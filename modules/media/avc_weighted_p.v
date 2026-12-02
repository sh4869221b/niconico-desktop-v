module media

struct AvcPredWeight {
	denom  int
	factor int = 1
	offset int
}

struct AvcPredWeights {
	y  AvcPredWeight
	cb AvcPredWeight
	cr AvcPredWeight
}

struct AvcPredWeightTable {
mut:
	entries [max_avc_cabac_references]AvcPredWeights = [max_avc_cabac_references]AvcPredWeights{init: AvcPredWeights{}}
}

// H.264 7.3.3.2 and 7.4.3.2: 4:2:0, one weight entry per active list-0 slot.
fn avc_pred_weight_table(mut r Bits, active_refs int) !AvcPredWeightTable {
	luma_denom := r.ue()!
	chroma_denom := r.ue()!
	if luma_denom > 7 || chroma_denom > 7 {
		return error('invalid AVC prediction weight denominator')
	}
	mut weights := AvcPredWeightTable{}
	for index in 0 .. active_refs {
		weights.entries[index] = avc_pred_weight_entry(mut r, int(luma_denom), int(chroma_denom))!
	}
	return weights
}

fn avc_pred_weight_entry(mut r Bits, luma_denom int, chroma_denom int) !AvcPredWeights {
	y := if r.read(1)! == 1 {
		avc_read_pred_weight(mut r, luma_denom)!
	} else {
		AvcPredWeight{
			denom:  luma_denom
			factor: 1 << luma_denom
		}
	}
	mut cb := AvcPredWeight{
		denom:  chroma_denom
		factor: 1 << chroma_denom
	}
	mut cr := cb
	if r.read(1)! == 1 {
		cb = avc_read_pred_weight(mut r, chroma_denom)!
		cr = avc_read_pred_weight(mut r, chroma_denom)!
	}
	return AvcPredWeights{y, cb, cr}
}

fn avc_read_pred_weight(mut r Bits, denom int) !AvcPredWeight {
	factor := r.se()!
	offset := r.se()!
	if factor < -128 || factor > 127 || offset < -128 || offset > 127 {
		return error('invalid signed AVC prediction weight or offset')
	}
	return AvcPredWeight{denom, factor, offset}
}

// 8.4.2.3.2, Eq. (8-274). Clip the weighted 8-bit prediction before
// adding the residual. P_Skip uses this same list-0 prediction process.
fn (weights AvcPredWeights) apply(part AvcPartition, mut y AvcPlane, mut cb AvcPlane, mut cr AvcPlane) {
	weights.y.apply(part, 1, mut y)
	weights.cb.apply(part, 2, mut cb)
	weights.cr.apply(part, 2, mut cr)
}

fn (weight AvcPredWeight) apply(part AvcPartition, scale int, mut plane AvcPlane) {
	if weight.factor == (1 << weight.denom) && weight.offset == 0 {
		return
	}
	width := part.width / scale
	height := part.height / scale
	start := (part.y / scale) * plane.stride + part.x / scale
	round := if weight.denom == 0 { 0 } else { 1 << (weight.denom - 1) }
	for row in 0 .. height {
		row_start := start + row * plane.stride
		for i in row_start .. row_start + width {
			value := (weight.factor * int(plane.pixels[i]) + round) >> weight.denom
			plane.pixels[i] = u8(avc_clip(value + weight.offset, 255))
		}
	}
}
