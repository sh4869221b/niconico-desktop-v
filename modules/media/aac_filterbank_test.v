module media

import math

fn test_aac_imdct_cache_preserves_direct_transform_bits() {
	for size in [aac_short_samples, aac_frame_samples] {
		for sparse in [true, false] {
			mut bins := []f64{len: size}
			for k in 0 .. bins.len {
				if !sparse || k in [0, 9, 63, 64, size - 1] {
					bins[k] = f64(k % 17 - 8) / f64(k % 13 + 1)
				}
			}
			actual := aac_imdct(bins)
			mut direct := []f64{len: 2 * size}
			for k, value in bins {
				if value == 0 {
					continue
				}
				angle := math.pi * (f64(k) + 0.5) / size
				for n in 0 .. direct.len {
					direct[n] += value * math.cos(angle * (f64(n) + 0.5 + size / 2))
				}
			}
			for n, sample in actual {
				assert math.f64_bits(sample) == math.f64_bits(direct[n])
			}
		}
	}
}
