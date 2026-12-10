module media

struct AvcMotionPolicy {
	// All limits are in quarter-luma sample units and exclusive on the positive side.
	max_x       int  = 32768
	max_y       int  = 32768
	allow_edges bool = true
	max_reorder ?u32 // When the VUI contains bitstream_restriction_flag.
}

// Annex A, Table A-1, and E.2.1. Use the stricter of the level and VUI limits.
fn avc_inter_motion_policy(sps Sps) !AvcMotionPolicy {
	vertical := match sps.level {
		10 {
			64
		}
		11 {
			if sps.compatibility & 0x10 != 0 { 64 } else { 128 }
		} // Level 1b
		12, 13, 20 {
			128
		}
		21, 22, 30 {
			256
		}
		31, 32, 40, 41, 42, 50, 51, 52 {
			512
		}
		60, 61, 62 {
			8192
		}
		else {
			return error('unsupported AVC inter level')
		}
	}
	horizontal_limit := if sps.level < 60 { 8192 } else { 32768 }
	vertical_limit := 4 * vertical
	return AvcMotionPolicy{
		max_x:       if sps.motion.max_x < horizontal_limit {
			sps.motion.max_x
		} else {
			horizontal_limit
		}
		max_y:       if sps.motion.max_y < vertical_limit {
			sps.motion.max_y
		} else {
			vertical_limit
		}
		allow_edges: sps.motion.allow_edges
		max_reorder: sps.motion.max_reorder
	}
}

struct AvcReferencePlane {
	samples []u8
	width   int
	height  int
}

// 8.4.2.2. Clip each integer tap, including taps of an otherwise in-picture position.
fn (plane AvcReferencePlane) at(x int, y int) int {
	return int(plane.samples[avc_clip(y, plane.height - 1) * plane.width +
		avc_clip(x, plane.width - 1)])
}

const avc_half_taps = [1, -5, 20, 20, -5, 1]!

fn (plane AvcReferencePlane) half_raw(x int, y int, dx int, dy int) int {
	// The horizontal and vertical callers always use a unit step on one axis.
	// Keep per-tap clipping when any of the six taps crosses the picture edge.
	first_x := x - 2 * dx
	first_y := y - 2 * dy
	if first_x >= 0 && first_y >= 0 && x + 3 * dx < plane.width && y + 3 * dy < plane.height {
		step := dx + dy * plane.width
		tap := first_y * plane.width + first_x
		return int(plane.samples[tap]) + int(plane.samples[tap + 5 * step]) -
			5 * (int(plane.samples[tap + step]) + int(plane.samples[tap + 4 * step])) +
			20 * (int(plane.samples[tap + 2 * step]) + int(plane.samples[tap + 3 * step]))
	}
	mut sum := 0
	for i, weight in avc_half_taps {
		d := i - 2
		sum += weight * plane.at(x + d * dx, y + d * dy)
	}
	return sum
}

fn (plane AvcReferencePlane) half_horizontal(x int, y int) int {
	return avc_clip((plane.half_raw(x, y, 1, 0) + 16) >> 5, 255)
}

fn (plane AvcReferencePlane) half_vertical(x int, y int) int {
	return avc_clip((plane.half_raw(x, y, 0, 1) + 16) >> 5, 255)
}

fn (plane AvcReferencePlane) half_diagonal(x int, y int) int {
	mut sum := 0
	for i, weight in avc_half_taps {
		// The horizontal results remain signed and unrounded between passes.
		sum += weight * plane.half_raw(x, y + i - 2, 1, 0)
	}
	return avc_clip((sum + 512) >> 10, 255)
}

fn avc_average_samples(a int, b int) int {
	return (a + b + 1) >> 1
}

// 8.4.2.2.1 and Table 8-12. frac_x/y select one of the 16 luma phases.
fn (plane AvcReferencePlane) luma(x int, y int, frac_x int, frac_y int) int {
	if frac_y == 0 {
		if frac_x == 0 {
			return plane.at(x, y)
		}
		half := plane.half_horizontal(x, y)
		return if frac_x == 2 {
			half
		} else {
			avc_average_samples(half, plane.at(x + frac_x / 2, y))
		}
	}
	if frac_x == 0 {
		half := plane.half_vertical(x, y)
		return if frac_y == 2 {
			half
		} else {
			avc_average_samples(half, plane.at(x, y + frac_y / 2))
		}
	}
	if frac_x == 2 && frac_y == 2 {
		return plane.half_diagonal(x, y)
	}
	if frac_x == 2 {
		return avc_average_samples(plane.half_diagonal(x, y), plane.half_horizontal(x,
			y + frac_y / 2))
	}
	if frac_y == 2 {
		return avc_average_samples(plane.half_diagonal(x, y), plane.half_vertical(x + frac_x / 2,
			y))
	}
	return avc_average_samples(plane.half_horizontal(x, y + frac_y / 2), plane.half_vertical(x +
		frac_x / 2, y))
}

// 8.4.2.2.2. In 4:2:0 the input phases are eighths of a chroma sample.
fn (plane AvcReferencePlane) chroma(x int, y int, frac_x int, frac_y int) int {
	if frac_x == 0 && frac_y == 0 {
		return plane.at(x, y)
	}
	left := 8 - frac_x
	top := 8 - frac_y
	return (left * top * plane.at(x, y) + frac_x * top * plane.at(x + 1, y) +
		left * frac_y * plane.at(x, y + 1) + frac_x * frac_y * plane.at(x + 1, y + 1) + 32) >> 6
}

// The integer part rounds down, and the phase is always nonnegative.
fn avc_motion_phase(component int, scale int) (int, int) {
	remainder := component % scale
	phase := if remainder < 0 { remainder + scale } else { remainder }
	return (component - phase) / scale, phase
}

// Bounds of all taps with nonzero contribution along one axis.
fn avc_taps_in_picture(origin int, phase int, size int, length int, chroma bool) bool {
	if phase == 0 {
		return origin >= 0 && origin + size <= length
	}
	if chroma {
		return origin >= 0 && origin + size < length
	}
	return origin >= 2 && origin + size + 3 <= length
}

fn avc_predict_plane(plane AvcReferencePlane, part AvcPartition, motion AvcMotion,
	chroma bool, allow_edges bool, mut output []u8) ! {
	avc_predict_plane_into(plane, part, motion, chroma, allow_edges, part.y * plane.width + part.x,
		plane.width, mut output)!
}

fn avc_predict_plane_into(plane AvcReferencePlane, part AvcPartition, motion AvcMotion,
	chroma bool, allow_edges bool, start int, stride int, mut output []u8) ! {
	scale := if chroma { 8 } else { 4 }
	offset_x, frac_x := avc_motion_phase(motion.x, scale)
	offset_y, frac_y := avc_motion_phase(motion.y, scale)
	x := part.x + offset_x
	y := part.y + offset_y
	in_picture := avc_taps_in_picture(x, frac_x, part.width, plane.width, chroma)
		&& avc_taps_in_picture(y, frac_y, part.height, plane.height, chroma)
	if !allow_edges && !in_picture {
		return error('AVC reference taps exceed picture boundaries forbidden by the VUI')
	}
	if frac_x == 0 && frac_y == 0 && in_picture {
		for row in 0 .. part.height {
			dst := start + row * stride
			src := (y + row) * plane.width + x
			copy(mut output[dst..dst + part.width], plane.samples[src..src + part.width])
		}
		return
	}
	// The existing footprint check covers every tap with nonzero weight.
	if chroma && in_picture {
		if frac_x == 0 || frac_y == 0 {
			phase := frac_x + frac_y
			inverse := 8 - phase
			step := if frac_x == 0 { plane.width } else { 1 }
			for row in 0 .. part.height {
				dst := start + row * stride
				src := (y + row) * plane.width + x
				for col in 0 .. part.width {
					tap := src + col
					sum := inverse * int(plane.samples[tap]) + phase * int(plane.samples[tap + step])
					output[dst + col] = u8((sum + 4) >> 3)
				}
			}
		} else {
			left := 8 - frac_x
			top := 8 - frac_y
			w00, w10 := left * top, frac_x * top
			w01, w11 := left * frac_y, frac_x * frac_y
			for row in 0 .. part.height {
				dst := start + row * stride
				src := (y + row) * plane.width + x
				below := src + plane.width
				for col in 0 .. part.width {
					sum := w00 * int(plane.samples[src + col]) + w10 * int(plane.samples[src + col + 1]) +
						w01 * int(plane.samples[below + col]) + w11 * int(plane.samples[below + col + 1])
					output[dst + col] = u8((sum + 32) >> 6)
				}
			}
		}
		return
	}
	for row in 0 .. part.height {
		dst := start + row * stride
		for col in 0 .. part.width {
			pixel := if chroma {
				plane.chroma(x + col, y + row, frac_x, frac_y)
			} else {
				plane.luma(x + col, y + row, frac_x, frac_y)
			}
			output[dst + col] = u8(pixel)
		}
	}
}
