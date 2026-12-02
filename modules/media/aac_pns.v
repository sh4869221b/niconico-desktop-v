module media

import math

const aac_noise_codebook = 13

struct AacPnsBands {
	gains []f64
}

fn (bands AacPnsBands) gain_at(index int) f64 {
	return if index < bands.gains.len { bands.gains[index] } else { 0.0 }
}

struct AacPnsRng {
mut:
	state u32 = 0x9e3779b9
}

fn (mut rng AacPnsRng) next_signed() f64 {
	// Xorshift32, with a fixed nonzero initial state for repeatable decoding.
	rng.state ^= rng.state << 13
	rng.state ^= rng.state >> 17
	rng.state ^= rng.state << 5
	return f64(rng.state) / 2147483648.0 - 1.0
}

// ISO/IEC 14496-3 PNS uses unit-length noise vectors per physical window
// and scalefactor band. The bitstream specifies gain and stereo correlation.
fn (mut unit AacAccessUnit) apply_pns(mut rng AacPnsRng) {
	for channel in 0 .. unit.spectra.len {
		noise := unit.spectra[channel].pns
		if noise.gains.len == 0 {
			continue
		}
		peer := unit.spectra[1 - channel].pns
		info := unit.spectra[channel].info
		mut first_window := 0
		for group, length in info.group_lengths {
			for window in first_window .. first_window + length {
				base := window * info.window_size
				for band in 0 .. info.max_sfb {
					index := group * info.max_sfb + band
					gain := noise.gains[index]
					if gain == 0 {
						continue
					}
					// A shared mask requests correlation only when both bands use PNS.
					peer_gain := if index < unit.ms_mask.len && unit.ms_mask[index] {
						peer.gain_at(index)
					} else {
						0.0
					}
					if channel == 1 && peer_gain > 0 {
						continue // The left band already supplied this vector.
					}
					first := base + info.band_offsets[band]
					end := base + info.band_offsets[band + 1]
					mut energy := 0.0
					for bin in first .. end {
						value := rng.next_signed()
						unit.spectra[channel].bins[bin] = value
						energy += value * value
					}
					// AAC bands have multiple bins. An advancing nonzero xorshift
					// state cannot yield zero for every bin of a band.
					norm := math.sqrt(energy)
					for bin in first .. end {
						value := unit.spectra[channel].bins[bin] / norm
						unit.spectra[channel].bins[bin] = value * gain
						if peer_gain > 0 {
							unit.spectra[1].bins[bin] = value * peer_gain
						}
					}
				}
			}
			first_window += length
		}
	}
}
