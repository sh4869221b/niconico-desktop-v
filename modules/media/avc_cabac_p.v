module media

struct AvcCabacModels {
mut:
	contexts [400]AvcCabacContext
}

fn avc_cabac_p_models(qp int) AvcCabacModels {
	mut models := AvcCabacModels{}
	for pair in avc_cabac_p_params {
		models.contexts[pair[0]] = avc_cabac_context(i8(pair[1]), i8(pair[2]), qp)
	}
	return models
}

fn (mut models AvcCabacModels) bin(mut a AvcCabac, index int) !int {
	return a.regular(mut models.contexts[index])
}

// 9.3.2.3. The escape is unsigned and uses bypass bins. Its known ceiling
// bounds both the prefix loop and subsequent binary part.
fn avc_cabac_exp_suffix(mut a AvcCabac, order int, limit int) !int {
	mut prefix := 0
	for k in order .. 16 {
		if a.bypass()! == 0 {
			mut suffix := 0
			for _ in 0 .. k {
				suffix = suffix * 2 + a.bypass()!
			}
			if suffix <= limit - prefix {
				return prefix + suffix
			}
			break
		}
		prefix += 1 << k
		if prefix > limit {
			break
		}
	}
	return error('AVC CABAC Exp-Golomb suffix exceeds bound')
}

fn avc_cabac_signed_magnitude(mut a AvcCabac, magnitude int) !int {
	if magnitude == 0 {
		return 0
	}
	if a.bypass()! == 1 {
		return -magnitude
	}
	if magnitude == 32768 {
		return error('positive AVC CABAC signed value exceeds bound')
	}
	return magnitude
}

// Table 9-39. The first MVD bin has ctxIdxInc=0 when external neighbours
// are unavailable. Subsequent prefixes use offsets 3,4,5,6 and then 6.
fn (mut models AvcCabacModels) mvd(mut a AvcCabac, base int) !int {
	for magnitude in 0 .. 9 {
		inc := if magnitude == 0 { 0 } else { avc_clip(magnitude + 2, 6) }
		if models.bin(mut a, base + inc)! == 0 {
			return avc_cabac_signed_magnitude(mut a, magnitude)
		}
	}
	escape := avc_cabac_exp_suffix(mut a, 3, 32768 - 9)!
	return avc_cabac_signed_magnitude(mut a, 9 + escape)
}

// 9.3.3.1.1.4. Only neighbours within the same macroblock can contribute.
fn (mut models AvcCabacModels) luma_pattern(mut a AvcCabac) !int {
	mut pattern := 0
	for i in 0 .. 4 {
		mut inc := 0
		if i % 2 != 0 && pattern & (1 << (i - 1)) == 0 {
			inc++
		}
		if i >= 2 && pattern & (1 << (i - 2)) == 0 {
			inc += 2
		}
		if models.bin(mut a, 73 + inc)! == 1 {
			pattern |= 1 << i
		}
	}
	return pattern
}

struct AvcCabacResidualLayout {
	count        int
	significant  int
	last         int
	level        int
	gt_one_limit int
}

// Tables 9-40 and 9-42, progressive 8-bit 4:2:0. These layouts correspond
// to block categories 0 (I16 luma DC), 2 (luma 4x4) and 3 (chroma DC).
const avc_cabac_i16_dc_layout = AvcCabacResidualLayout{16, 105, 166, 227, 4}
const avc_cabac_luma4_layout = AvcCabacResidualLayout{16, 134, 195, 247, 4}
const avc_cabac_chroma_dc_layout = AvcCabacResidualLayout{4, 149, 210, 257, 3}

// Tables 9-34 and 9-40, equations 9-23/24.
fn (mut models AvcCabacModels) level(mut a AvcCabac, layout AvcCabacResidualLayout,
	eq_one int, gt_one int) !int {
	first_inc := if gt_one == 0 { avc_clip(eq_one + 1, 4) } else { 0 }
	next := layout.level + 5 + avc_clip(gt_one, layout.gt_one_limit)
	for minus_one in 0 .. 14 {
		index := if minus_one == 0 { layout.level + first_inc } else { next }
		if models.bin(mut a, index)! == 0 {
			return avc_cabac_signed_magnitude(mut a, minus_one + 1)
		}
	}
	escape := avc_cabac_exp_suffix(mut a, 0, 32768 - 15)!
	return avc_cabac_signed_magnitude(mut a, 15 + escape)
}

fn (mut models AvcCabacModels) residual(mut a AvcCabac, layout AvcCabacResidualLayout) !AvcCoefficients {
	mut scans := [16]int{}
	mut count := 0
	mut last_found := false
	for scan in 0 .. layout.count - 1 {
		if models.bin(mut a, layout.significant + scan)! == 1 {
			scans[count] = scan
			count++
			if models.bin(mut a, layout.last + scan)! == 1 {
				last_found = true
				break
			}
		}
	}
	if !last_found {
		scans[count] = layout.count - 1
		count++
	}
	mut coeffs := [16]int{}
	mut eq_one := 0
	mut gt_one := 0
	for i := count - 1; i >= 0; i-- {
		level := models.level(mut a, layout, eq_one, gt_one)!
		pos := if layout.count == 4 { scans[i] } else { avc_zigzag4[scans[i]] }
		coeffs[pos] = level
		if level == 1 || level == -1 {
			eq_one++
		} else {
			gt_one++
		}
	}
	return AvcCoefficients{
		values: coeffs
		count:  u8(count)
	}
}

// Cb DC then Cr DC. Unavailable neighbouring MBs give ctxIdxInc 0 in P
// and 3 in intra; both components share the adaptation state.
fn (mut models AvcCabacModels) chroma_dc(mut a AvcCabac, intra bool) !AvcCabacChromaDC {
	index := if intra { 100 } else { 97 }
	cb := if models.bin(mut a, index)! == 1 {
		models.residual(mut a, avc_cabac_chroma_dc_layout)!
	} else {
		AvcCoefficients{}
	}
	cr := if models.bin(mut a, index)! == 1 {
		models.residual(mut a, avc_cabac_chroma_dc_layout)!
	} else {
		AvcCoefficients{}
	}
	if cb.count == 0 && cr.count == 0 {
		return error('High AVC CABAC chroma pattern marks empty DC blocks')
	}
	return AvcCabacChromaDC{
		cb: cb
		cr: cr
	}
}

struct AvcCabacChromaDC {
	cb AvcCoefficients
	cr AvcCoefficients
}

struct AvcCabacPMacroblock {
	motion      AvcMotion
	pattern     int
	luma_blocks [16]AvcCoefficients // Raster positions, independent of CABAC scan order.
	chroma_dc   AvcCabacChromaDC
	skipped     bool
}

fn avc_cabac_p_macroblock(mut a AvcCabac, qp int, transform8x8 bool) !AvcCabacPMacroblock {
	mut skip := avc_cabac_skip_contexts(.p, 0, qp)!
	if skip.read(mut a, false, false)! {
		return AvcCabacPMacroblock{
			skipped: true
		}
	}
	mut models := avc_cabac_p_models(qp)
	// Table 9-37: only code 000 (P_L0_16x16). Ref index and MVP are zero.
	if models.bin(mut a, 14)! != 0 || models.bin(mut a, 15)! != 0 || models.bin(mut a, 16)! != 0 {
		return error('High AVC CABAC requires P_L0_16x16 or P_Skip')
	}
	motion := AvcMotion{
		x: models.mvd(mut a, 40)!
		y: models.mvd(mut a, 47)!
	}
	pattern := models.luma_pattern(mut a)!
	chroma := models.bin(mut a, 77)! == 1
	if chroma && models.bin(mut a, 81)! != 0 {
		return error('High AVC CABAC chroma AC is unsupported')
	}
	mut blocks := [16]AvcCoefficients{}
	if pattern != 0 || chroma {
		if pattern != 0 && transform8x8 && models.bin(mut a, 399)! != 0 {
			return error('High AVC CABAC 8x8 transform is unsupported')
		}
		if models.bin(mut a, 60)! != 0 {
			return error('High AVC CABAC requires mb_qp_delta zero')
		}
		mut nonzero := 0
		for index in 0 .. 16 {
			group := 1 << (index / 4)
			if pattern & group == 0 {
				continue
			}
			x, y := avc_block_position(index, 4)
			pos := y * 4 + x
			left := x > 0 && blocks[pos - 1].count != 0
			above := y > 0 && blocks[pos - 4].count != 0
			if models.bin(mut a, 93 + int(left) + 2 * int(above))! != 0 {
				blocks[pos] = models.residual(mut a, avc_cabac_luma4_layout)!
				nonzero |= group
			}
		}
		if nonzero != pattern {
			return error('High AVC CABAC luma pattern marks an empty group')
		}
	}
	chroma_dc := if chroma {
		models.chroma_dc(mut a, false)!
	} else {
		AvcCabacChromaDC{}
	}
	return AvcCabacPMacroblock{
		motion:      motion
		pattern:     pattern
		luma_blocks: blocks
		chroma_dc:   chroma_dc
	}
}
