module media

struct AvcCabacPModels {
mut:
	contexts [400]AvcCabacContext
}

fn avc_cabac_p_models(qp int) AvcCabacPModels {
	mut models := AvcCabacPModels{}
	for pair in avc_cabac_p_params {
		models.contexts[pair[0]] = avc_cabac_context(i8(pair[1]), i8(pair[2]), qp)
	}
	return models
}

fn (mut models AvcCabacPModels) bin(mut a AvcCabac, index int) !int {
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
fn (mut models AvcCabacPModels) mvd(mut a AvcCabac, base int) !int {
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
fn (mut models AvcCabacPModels) luma_pattern(mut a AvcCabac) !int {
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

// Tables 9-34 and 9-40, equations 9-23/24, and category 2 of Table 9-42.
fn (mut models AvcCabacPModels) level(mut a AvcCabac, eq_one int, gt_one int) !int {
	first_inc := if gt_one == 0 { avc_clip(eq_one + 1, 4) } else { 0 }
	next := 252 + avc_clip(gt_one, 4)
	for minus_one in 0 .. 14 {
		index := if minus_one == 0 { 247 + first_inc } else { next }
		if models.bin(mut a, index)! == 0 {
			return avc_cabac_signed_magnitude(mut a, minus_one + 1)
		}
	}
	escape := avc_cabac_exp_suffix(mut a, 0, 32768 - 15)!
	return avc_cabac_signed_magnitude(mut a, 15 + escape)
}

fn (mut models AvcCabacPModels) luma4(mut a AvcCabac) !AvcCoefficients {
	mut scans := [16]int{}
	mut count := 0
	mut last_found := false
	for scan in 0 .. 15 {
		if models.bin(mut a, 134 + scan)! == 1 {
			scans[count] = scan
			count++
			if models.bin(mut a, 195 + scan)! == 1 {
				last_found = true
				break
			}
		}
	}
	if !last_found {
		scans[count] = 15
		count++
	}
	mut coeffs := [16]int{}
	mut eq_one := 0
	mut gt_one := 0
	for i := count - 1; i >= 0; i-- {
		level := models.level(mut a, eq_one, gt_one)!
		coeffs[avc_zigzag4[scans[i]]] = level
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

struct AvcCabacPMacroblock {
	motion      AvcMotion
	pattern     int
	luma_blocks [16]AvcCoefficients // Raster positions, independent of CABAC scan order.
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
	if models.bin(mut a, 77)! != 0 {
		return error('High AVC CABAC chroma residual is unsupported')
	}
	mut blocks := [16]AvcCoefficients{}
	if pattern != 0 {
		if transform8x8 && models.bin(mut a, 399)! != 0 {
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
				blocks[pos] = models.luma4(mut a)!
				nonzero |= group
			}
		}
		if nonzero != pattern {
			return error('High AVC CABAC luma pattern marks an empty group')
		}
	}
	return AvcCabacPMacroblock{
		motion:      motion
		pattern:     pattern
		luma_blocks: blocks
	}
}
