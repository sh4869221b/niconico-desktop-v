module media

import math

const aac_tns_long_order = 12
const aac_tns_short_order = 7

struct AacTnsFilter {
	first   int
	end     int
	reverse bool
	order   int
	lpc     [aac_tns_long_order]f64
}

// ISO/IEC 13818-7, 7.1.6 and 14.3. Bounds are local to each physical
// window, and each filter's length advances the next filter's upper bound.
fn aac_read_tns(mut r Bits, info AacIcs, rate int) ![]AacTnsFilter {
	if rate !in [44100, 48000] {
		return error('unsupported AAC TNS sample rate')
	}
	short := info.sequence == .eight_short
	window_count := if short { aac_short_windows } else { 1 }
	max_order := if short { aac_tns_short_order } else { aac_tns_long_order }
	max_bands := if short {
		14
	} else if rate == 48000 {
		40
	} else {
		42
	}
	band_limit := math.min(max_bands, info.max_sfb)
	mut filters := []AacTnsFilter{}
	for window in 0 .. window_count {
		count := int(r.read(if short { 1 } else { 2 })!)
		if count == 0 {
			continue
		}
		resolution := 3 + int(r.read(1)!)
		base := window * info.window_size
		mut bottom := info.band_offsets.len - 1
		for _ in 0 .. count {
			length := int(r.read(if short { 4 } else { 6 })!)
			order := int(r.read(if short { 3 } else { 5 })!)
			top := bottom
			bottom = math.max(0, top - length)
			if order == 0 {
				continue
			}
			if order > max_order {
				return error('AAC-LC TNS filter order exceeds ${max_order}')
			}
			reverse := r.read(1)! != 0
			coefficient_bits := resolution - int(r.read(1)!)
			mut lpc := [aac_tns_long_order]f64{}
			for stage in 0 .. order {
				word := int(r.read(coefficient_bits)!)
				reflection := aac_tns_reflection(word, coefficient_bits, resolution)
				previous := lpc
				// Step up the prediction order using the previous stage's terms.
				for lag in 0 .. stage {
					lpc[lag] = previous[lag] + reflection * previous[stage - 1 - lag]
				}
				lpc[stage] = reflection
			}
			first := base + info.band_offsets[math.min(bottom, band_limit)]
			end := base + info.band_offsets[math.min(top, band_limit)]
			if first < end {
				filters << AacTnsFilter{
					first:   first
					end:     end
					reverse: reverse
					order:   order
					lpc:     lpc
				}
			}
		}
	}
	return filters
}

fn aac_tns_reflection(word int, coefficient_bits int, resolution int) f64 {
	// Compression changes the sign-extension width, while the window's
	// resolution still determines the inverse quantization step.
	midpoint := 1 << (coefficient_bits - 1)
	signed_value := if word < midpoint { word } else { word - 2 * midpoint }
	levels := 1 << resolution
	denominator := if signed_value < 0 { levels + 1 } else { levels - 1 }
	return math.sin(math.pi * f64(signed_value) / denominator)
}

fn (mut spectrum AacSpectrum) apply_tns() ! {
	// Reserve enough headroom for the IMDCT sum and subsequent overlap-add.
	bin_limit := math.max_f64 / (4.0 * aac_frame_samples)
	for filter in spectrum.tns_filters {
		step := if filter.reverse { -1 } else { 1 }
		start := if filter.reverse { filter.end - 1 } else { filter.first }
		for position in 0 .. filter.end - filter.first {
			bin := start + step * position
			mut value := spectrum.bins[bin]
			// Use only outputs from this filter's current window and band range.
			for lag in 1 .. math.min(position, filter.order) + 1 {
				value -= filter.lpc[lag - 1] * spectrum.bins[bin - lag * step]
			}
			if !math.is_finite(value) || math.abs(value) > bin_limit {
				return error('AAC TNS spectrum overflow')
			}
			spectrum.bins[bin] = value
		}
	}
}
