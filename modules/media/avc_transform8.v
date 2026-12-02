module media

// ITU-T H.264 (08/2024), 8.5.9. The position classes repeat every four rows and columns.
const avc_scale8_class = [[0, 3, 4, 3]!, [3, 1, 5, 1]!, [4, 5, 2, 5]!,
	[3, 1, 5, 1]!]!
const avc_scale8_norm = [[20, 18, 32, 19, 25, 24]!, [22, 19, 35, 21, 28, 26]!,
	[26, 23, 42, 24, 33, 31]!, [28, 25, 45, 26, 35, 33]!, [32, 28, 51, 30, 40, 38]!,
	[36, 32, 58, 34, 46, 43]!]!

// 8.5.13.2 uses the same butterfly for horizontal and vertical passes.
fn avc_transform8_line(d [8]int) ![8]int {
	e := [d[0] + d[4], -d[3] + d[5] - d[7] - (d[7] >> 1), d[0] - d[4],
		d[1] + d[7] - d[3] - (d[3] >> 1), (d[2] >> 1) - d[6], -d[1] + d[7] + d[5] + (d[5] >> 1),
		d[2] + (d[6] >> 1), d[3] + d[5] + d[1] + (d[1] >> 1)]!
	for value in e {
		avc_checked_transform(i64(value))!
	}
	f := [e[0] + e[6], e[1] + (e[7] >> 2), e[2] + e[4], e[3] + (e[5] >> 2), e[2] - e[4],
		(e[3] >> 2) - e[5], e[0] - e[6], e[7] - (e[1] >> 2)]!
	for value in f {
		avc_checked_transform(i64(value))!
	}
	result := [f[0] + f[7], f[2] + f[5], f[4] + f[3], f[6] + f[1], f[6] - f[1], f[4] - f[3],
		f[2] - f[5], f[0] - f[7]]!
	for value in result {
		avc_checked_transform(i64(value))!
	}
	return result
}

// x8 and y8 are absolute 8x8 block coordinates. Prediction is already in pixels.
fn (mut plane AvcPlane) add_residual8(x8 int, y8 int, coeffs [64]int, qp int) ! {
	if qp < 0 || qp > 51 || plane.stride < 8 || x8 < 0 || x8 >= plane.stride / 8 || y8 < 0
		|| y8 >= plane.pixels.len / plane.stride / 8 {
		return error('invalid AVC 8x8 transform coordinates or QP')
	}
	mut rows := [64]int{}
	for y in 0 .. 8 {
		mut d := [8]int{}
		for x in 0 .. 8 {
			level := avc_checked_transform(i64(coeffs[y * 8 + x]))!
			class := avc_scale8_class[y % 4][x % 4]
			// 8.5.13.1, flat scaling list = 16. A single rounded division
			// also represents the exact left shift at QP >= 36.
			product := i64(level) * 16 * avc_scale8_norm[qp % 6][class] * (1 << (qp / 6))
			d[x] = avc_checked_transform((product + 32) >> 6)!
		}
		row := avc_transform8_line(d)!
		for x in 0 .. 8 {
			rows[y * 8 + x] = row[x]
		}
	}
	mut residual := [64]int{}
	for x in 0 .. 8 {
		mut column := [8]int{}
		for y in 0 .. 8 {
			column[y] = rows[y * 8 + x]
		}
		output := avc_transform8_line(column)!
		for y in 0 .. 8 {
			if output[y] > 32735 {
				return error('AVC 8x8 residual exceeds 8-bit profile range')
			}
			residual[y * 8 + x] = (output[y] + 32) >> 6
		}
	}
	for y in 0 .. 8 {
		start := (y8 * 8 + y) * plane.stride + x8 * 8
		for x in 0 .. 8 {
			plane.pixels[start + x] = u8(avc_clip(int(plane.pixels[start + x]) + residual[y * 8 + x],
				255))
		}
	}
}
