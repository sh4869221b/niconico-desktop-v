module media

import math

const aac_intensity_out_of_phase = 14
const aac_intensity_in_phase = 15

@[inline]
fn aac_is_intensity(book int) bool {
	return book == aac_intensity_in_phase || book == aac_intensity_out_of_phase
}

// ISO/IEC 14496-3 §4.6.8.2.3. PNS has supplied any left-channel noise
// before the right channel is restored. Both channels still precede TNS.
fn (mut unit AacAccessUnit) apply_intensity() ! {
	gains := unit.spectra[1].intensity_gains
	if gains.len == 0 {
		return
	}
	info := unit.spectra[1].info
	mut first_window := 0
	for group, length in info.group_lengths {
		for band in 0 .. info.max_sfb {
			index := group * info.max_sfb + band
			mut gain := gains[index]
			if gain == 0 {
				continue
			}
			// Only an explicitly transmitted ms_used bit changes the IS phase.
			if unit.ms_mode == 1 && unit.ms_mask[index] {
				gain = -gain
			}
			start, end := info.band_offsets[band], info.band_offsets[band + 1]
			for window in first_window .. first_window + length {
				base := window * info.window_size
				for bin in base + start .. base + end {
					value := unit.spectra[0].bins[bin] * gain
					if !math.is_finite(value) || math.abs(value) > aac_spectral_bin_limit {
						return error('AAC intensity spectrum overflow')
					}
					unit.spectra[1].bins[bin] = value
				}
			}
		}
		first_window += length
	}
}
