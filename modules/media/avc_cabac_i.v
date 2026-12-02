module media

fn avc_cabac_i_models(qp int) AvcCabacModels {
	mut models := AvcCabacModels{}
	for pair in avc_cabac_i_params {
		models.contexts[pair[0]] = avc_cabac_context(i8(pair[1]), i8(pair[2]), qp)
	}
	return models
}

struct AvcCabacI16Macroblock {
	luma_dc   AvcCoefficients
	chroma_dc AvcCabacChromaDC
}

// Table 9-36 after the initial one and a zero termination bin. Restrict
// I16 to the DC predictions permitted with neither left nor top samples.
fn avc_cabac_i16_macroblock(mut a AvcCabac, mut models AvcCabacModels) !AvcCabacI16Macroblock {
	if models.bin(mut a, 6)! != 0 {
		return error('High AVC CABAC I16 luma AC is unsupported')
	}
	chroma := models.bin(mut a, 7)! == 1
	if chroma && models.bin(mut a, 8)! != 0 {
		return error('High AVC CABAC chroma AC is unsupported')
	}
	pred_mode := 2 * models.bin(mut a, 9)! + models.bin(mut a, 10)!
	if pred_mode != 2 || models.bin(mut a, 64)! != 0 {
		return error('High AVC CABAC I16 requires DC prediction')
	}
	if models.bin(mut a, 60)! != 0 {
		return error('High AVC CABAC requires mb_qp_delta zero')
	}
	// Category 0, both neighbouring MBs unavailable for an intra slice.
	luma_dc := if models.bin(mut a, 88)! == 1 {
		models.residual(mut a, avc_cabac_i16_dc_layout)!
	} else {
		AvcCoefficients{}
	}
	chroma_dc := if chroma {
		models.chroma_dc(mut a, true)!
	} else {
		AvcCabacChromaDC{}
	}
	return AvcCabacI16Macroblock{
		luma_dc:   luma_dc
		chroma_dc: chroma_dc
	}
}

fn avc_cabac_i16_frame(sample Sample, qp int, chroma_offset int, mb AvcCabacI16Macroblock) !VideoFrame {
	mut y := avc_plane(1, 1, 16)
	mut cb := avc_plane(1, 1, 8)
	mut cr := avc_plane(1, 1, 8)
	// DC prediction with no neighbours (8.3.3.3 and 8.3.4.1).
	for i in 0 .. y.pixels.len {
		y.pixels[i] = 128
	}
	for i in 0 .. cb.pixels.len {
		cb.pixels[i] = 128
		cr.pixels[i] = 128
	}
	if mb.luma_dc.count != 0 {
		dc := avc_luma_dc(mb.luma_dc.values, qp)!
		for pos, value in dc {
			y.add_residual_block(pos % 4, pos / 4, [16]int{}, value, qp)!
		}
	}
	chroma_qp := avc_chroma_qp(qp, chroma_offset)
	cb.add_chroma_dc_blocks(mb.chroma_dc.cb, chroma_qp)!
	cr.add_chroma_dc_blocks(mb.chroma_dc.cr, chroma_qp)!
	return avc_cabac_frame(sample, y.pixels, cb.pixels, cr.pixels)
}
