module media

// ITU-T H.264 (08/2024), Table 9-24. I-slice initialization pairs
// for progressive luma 8x8 contexts 402 through 435.
const avc_cabac_i8_params = [[-17, 120]!, [-20, 112]!, [-18, 114]!,
	[-11, 85]!, [-15, 92]!, [-14, 89]!, [-26, 71]!, [-15, 81]!,
	[-14, 80]!, [0, 68]!, [-14, 70]!, [-24, 56]!, [-23, 68]!,
	[-24, 50]!, [-11, 74]!, [23, -13]!, [26, -13]!, [40, -15]!,
	[49, -14]!, [44, 3]!, [45, 6]!, [44, 34]!, [33, 54]!, [19, 82]!,
	[-3, 75]!, [-1, 23]!, [1, 34]!, [1, 43]!, [0, 54]!, [-2, 55]!,
	[0, 61]!, [1, 64]!, [0, 68]!, [-9, 92]!]!

fn (mut models AvcCabacModels) init_i8(qp int) {
	for i, pair in avc_cabac_i8_params {
		models.contexts[402 + i] = avc_cabac_context(i8(pair[0]), i8(pair[1]), qp)
	}
}

// Table 9-43, frame scan. Position 63 is inferred if no earlier last flag was set.
const avc_cabac_sig8_inc = [0, 1, 2, 3, 4, 5, 5, 4, 4, 3, 3, 4, 4, 4, 5, 5, 4, 4, 4, 4, 3, 3, 6,
	7, 7, 7, 8, 9, 10, 9, 8, 7, 7, 6, 11, 12, 13, 11, 6, 7, 8, 9, 14, 10, 9, 8, 6, 11, 12, 13,
	11, 6, 9, 14, 10, 9, 11, 12, 13, 11, 14, 10, 12]!
const avc_cabac_last8_inc = [0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2,
	2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 3, 3, 3, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4, 4, 5, 5, 5, 5, 6,
	6, 6, 6, 7, 7, 7, 7, 8, 8, 8]!

// Table 8-14. Convert a progressive zig-zag index to a row-major position.
const avc_zigzag8 = [0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40,
	48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30,
	37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63]!

// Tables 9-34 and 9-40, ctxBlockCat=5. 4:2:0 infers coded_block_flag=1
// for a coded luma 8x8 group. Residual levels are decoded in reverse scan order.
const avc_cabac_luma8_layout = AvcCabacResidualLayout{64, 402, 417, 426, 4}

fn (mut models AvcCabacModels) residual8(mut a AvcCabac) ![64]int {
	mut scans := [64]int{}
	mut count := 0
	for scan in 0 .. 64 {
		if scan == 63 {
			scans[count] = scan
			count++
			break
		}
		if models.bin(mut a, 402 + avc_cabac_sig8_inc[scan])! == 0 {
			continue
		}
		scans[count] = scan
		count++
		if models.bin(mut a, 417 + avc_cabac_last8_inc[scan])! == 1 {
			break
		}
	}
	mut values := [64]int{}
	mut eq_one := 0
	mut gt_one := 0
	for i := count - 1; i >= 0; i-- {
		level := models.level(mut a, avc_cabac_luma8_layout, eq_one, gt_one)!
		values[avc_zigzag8[scans[i]]] = level
		if level == 1 || level == -1 {
			eq_one++
		} else {
			gt_one++
		}
	}
	return values
}
