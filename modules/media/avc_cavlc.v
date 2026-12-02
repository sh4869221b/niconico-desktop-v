module media

const avc_zigzag4 = [0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15]!

fn avc_vlc(mut r Bits, codes []int, max_bits int) !int {
	mut word := u32(1)
	for _ in 0 .. max_bits {
		word = (word << 1) | r.read(1)!
		index := codes.index(int(word))
		if index >= 0 {
			return index
		}
	}
	return error('invalid AVC CAVLC codeword')
}

fn avc_coeff_token(mut r Bits, context int) !(int, int) {
	if context < 0 {
		code := avc_vlc(mut r, avc_chroma_dc_tokens, 8)!
		return code / 4, code % 4
	}
	if context >= 8 {
		code := int(r.read(6)!)
		if code == 3 {
			return 0, 0
		}
		return code / 4 + 1, code % 4
	}
	table := if context < 2 {
		0
	} else if context < 4 {
		1
	} else {
		2
	}
	code := avc_vlc(mut r, avc_coeff_tokens[table], 16)!
	return code / 4, code % 4
}

// ITU-T H.264, 9.2.2.1 limits level_prefix to 15 for Baseline.
fn avc_level(mut r Bits, suffix_length int, first_nontrailing bool) !int {
	mut prefix := 0
	for r.read(1)! == 0 {
		prefix++
		if prefix > 15 {
			return error('AVC CAVLC level prefix exceeds Baseline limit')
		}
	}
	suffix_bits := if prefix == 15 {
		12
	} else if prefix == 14 && suffix_length == 0 {
		4
	} else {
		suffix_length
	}
	mut code := (prefix * (1 << suffix_length)) + int(r.read(suffix_bits)!)
	if prefix == 15 && suffix_length == 0 {
		code += 15
	}
	if first_nontrailing {
		code += 2
	}
	return if code % 2 == 0 { (code + 2) / 2 } else { -(code + 1) / 2 }
}

struct AvcCoefficients {
	values [16]int
	count  u8
}

// Decode a 4x4 block, its 15 AC positions, or a 2x2 chroma DC block.
// Return raster-order coefficients so inverse transforms need no scan state.
fn avc_residual(mut r Bits, capacity int, context int) !AvcCoefficients {
	total, trailing := avc_coeff_token(mut r, context)!
	if total > capacity || trailing > total {
		return error('invalid AVC CAVLC coefficient count')
	}
	mut values := [16]int{}
	if total == 0 {
		return AvcCoefficients{}
	}
	mut levels := [16]int{}
	for i in 0 .. trailing {
		levels[i] = if r.read(1)! == 0 { 1 } else { -1 }
	}
	mut suffix_length := if total > 10 && trailing < 3 { 1 } else { 0 }
	for i in trailing .. total {
		level := avc_level(mut r, suffix_length, i == trailing && trailing < 3)!
		levels[i] = level
		if suffix_length == 0 {
			suffix_length = 1
		}
		abs_level := if level < 0 { -level } else { level }
		if suffix_length < 6 && abs_level > (3 << (suffix_length - 1)) {
			suffix_length++
		}
	}
	mut zeros := 0
	if total < capacity {
		zeros = if capacity == 4 {
			avc_vlc(mut r, avc_chroma_dc_zeros[total - 1], 3)!
		} else {
			avc_vlc(mut r, avc_total_zeros[total - 1], 9)!
		}
		if zeros > capacity - total {
			return error('AVC CAVLC total zeros exceed block')
		}
	}
	mut scan := total + zeros - 1
	for i in 0 .. total {
		pos := match capacity {
			4 { scan }
			15 { avc_zigzag4[scan + 1] }
			else { avc_zigzag4[scan] }
		}
		values[pos] = levels[i]
		if i + 1 == total {
			break
		}
		mut run := 0
		if zeros > 0 {
			table := if zeros > 6 { 6 } else { zeros - 1 }
			run = avc_vlc(mut r, avc_run_before[table], 11)!
			if run > zeros {
				return error('AVC CAVLC run exceeds remaining zeros')
			}
		}
		zeros -= run
		scan -= run + 1
	}
	return AvcCoefficients{
		values: values
		count:  u8(total)
	}
}

fn avc_coefficient_context(counts []u8, x int, y int, stride int) int {
	pos := y * stride + x
	left := if x > 0 { int(counts[pos - 1]) } else { 0 }
	top := if y > 0 { int(counts[pos - stride]) } else { 0 }
	return if x > 0 && y > 0 { (left + top + 1) / 2 } else { left + top }
}
