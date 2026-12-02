module media

// H.264 8.3.2.2. References form one line from the bottom-left sample to
// the top-right sample. Index 8 is the top-left corner, 9..24 the top row.
fn avc_filtered_edges8(pixels []u8, x int, y int, stride int) [25]int {
	mut raw := [25]int{}
	if x > 0 {
		for i in 0 .. 8 {
			raw[7 - i] = pixels[(y + i) * stride + x - 1]
		}
	}
	if y > 0 {
		for i in 0 .. 8 {
			raw[9 + i] = pixels[(y - 1) * stride + x + i]
		}
		// A bottom-right block cannot read from the next macroblock in its row.
		top_right := x <= stride - 16 && (x % 16 == 0 || y % 16 == 0)
		for i in 8 .. 16 {
			raw[9 + i] = if top_right { int(pixels[(y - 1) * stride + x + i]) } else { raw[16] }
		}
	}
	raw[8] = if x > 0 && y > 0 {
		int(pixels[(y - 1) * stride + x - 1])
	} else if y > 0 {
		raw[9]
	} else {
		raw[7]
	}
	// Equations 8-78..88. Unavailable references never participate in a
	// prediction. At a missing corner the adjacent endpoint is repeated.
	mut filtered := [25]int{}
	filtered[0] = avc_filter4(raw[0], raw[0], raw[1])
	for i in 1 .. 24 {
		filtered[i] = avc_filter4(raw[i - 1], raw[i], raw[i + 1])
	}
	filtered[24] = avc_filter4(raw[23], raw[24], raw[24])
	return filtered
}

// Offset zero is the corner. Transposing top and left reverses the line.
fn avc_ref8(edges [25]int, offset int) int {
	return edges[avc_clip(8 + offset, 24)]
}

fn avc_right8(edges [25]int, x int, y int, direction int) int {
	z := 2 * x - y
	if z < 0 {
		// Equations 8-102/103 and their transpose, including z = -1.
		center := direction * (z + 1)
		return avc_filter4(avc_ref8(edges, center - 1), avc_ref8(edges, center), avc_ref8(edges,
			center + 1))
	}
	k := x - (y >> 1)
	a := avc_ref8(edges, direction * k)
	b := avc_ref8(edges, direction * (k + 1))
	return if z % 2 == 0 {
		(a + b + 1) >> 1
	} else {
		avc_filter4(avc_ref8(edges, direction * (k - 1)), a, b)
	}
}

fn avc_left8(edges [25]int, x int, y int, direction int) int {
	k := x + (y >> 1) + 1
	a := avc_ref8(edges, direction * k)
	b := avc_ref8(edges, direction * (k + 1))
	return if y % 2 == 0 {
		(a + b + 1) >> 1
	} else {
		avc_filter4(a, b, avc_ref8(edges, direction * (k + 2)))
	}
}

// H.264 8.3.2.2.2..10, progressive 8-bit luma, one raster-ordered slice.
fn avc_predict8(pixels []u8, x int, y int, stride int, mode u8) ![64]int {
	if stride < 8 || stride % 8 != 0 || x < 0 || y < 0 || x % 8 != 0 || y % 8 != 0 || x > stride - 8
		|| y > pixels.len / stride - 8 {
		return error('invalid AVC Intra_8x8 block geometry')
	}
	if mode > 8 {
		return error('invalid AVC Intra_8x8 prediction mode')
	}
	if (y == 0 && mode in [u8(0), 3, 4, 5, 6, 7]) || (x == 0 && mode in [u8(1), 4, 5, 6, 8]) {
		return error('AVC Intra_8x8 prediction uses an unavailable edge')
	}
	edges := avc_filtered_edges8(pixels, x, y, stride)
	mut dc := 128
	if mode == 2 {
		count := 8 * (int(x > 0) + int(y > 0))
		if count != 0 {
			mut sum := 0
			for i in 1 .. 9 {
				if x > 0 {
					sum += avc_ref8(edges, -i)
				}
				if y > 0 {
					sum += avc_ref8(edges, i)
				}
			}
			dc = (sum + count / 2) / count
		}
	}
	mut prediction := [64]int{}
	for row in 0 .. 8 {
		for col in 0 .. 8 {
			prediction[row * 8 + col] = match mode {
				0 {
					avc_ref8(edges, col + 1)
				}
				1 {
					avc_ref8(edges, -row - 1)
				}
				2 {
					dc
				}
				3 {
					k := col + row + 2
					avc_filter4(avc_ref8(edges, k - 1), avc_ref8(edges, k), avc_ref8(edges,
						k + 1))
				}
				4 {
					k := col - row
					avc_filter4(avc_ref8(edges, k - 1), avc_ref8(edges, k), avc_ref8(edges,
						k + 1))
				}
				5 {
					avc_right8(edges, col, row, 1)
				}
				6 {
					avc_right8(edges, row, col, -1)
				}
				7 {
					avc_left8(edges, col, row, 1)
				}
				else {
					avc_left8(edges, row, col, -1)
				}
			}
		}
	}
	return prediction
}
