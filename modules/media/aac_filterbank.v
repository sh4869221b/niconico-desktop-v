module media

import math

const aac_transition_gap = (aac_frame_samples - aac_short_samples) / 2
const aac_sine_long = aac_sine_window(aac_frame_samples)
const aac_sine_short = aac_sine_window(aac_short_samples)
const aac_kbd_long = aac_kbd_window(aac_frame_samples, 4.0)
const aac_kbd_short = aac_kbd_window(aac_short_samples, 6.0)
// Reuse only the lowest 64 long-window bins and all short-window bins. The
// immutable rows cost 1.25 MiB and carry no per-track or per-generation state.
const aac_imdct_long_rows = aac_imdct_rows(aac_frame_samples, 64)
const aac_imdct_short_rows = aac_imdct_rows(aac_short_samples, aac_short_samples)

fn aac_sine_window(size int) []f64 {
	return []f64{len: size, init: math.sin(math.pi * (f64(index) + 0.5) / (2 * size))}
}

fn aac_bessel_i0(x f64) f64 {
	// I0(x) = sum over k of ((x/2)^k / k!)^2.
	ratio := x * x / 4.0
	mut term := 1.0
	mut sum := term
	for k in 1 .. 48 {
		term *= ratio / (k * k)
		sum += term
		if term <= sum * 1e-16 {
			break
		}
	}
	return sum
}

fn aac_kbd_window(size int, alpha f64) []f64 {
	mut half := []f64{len: size}
	mut sum := 0.0
	for i in 0 .. size {
		radius := 2.0 * f64(i) / size - 1.0
		sum += aac_bessel_i0(math.pi * alpha * math.sqrt(1.0 - radius * radius))
		half[i] = sum
	}
	sum += 1.0 // The Kaiser endpoint at i = size has I0(0) = 1.
	for i in 0 .. size {
		half[i] = math.sqrt(half[i] / sum)
	}
	return half
}

fn aac_imdct_rows(size int, rows int) []f64 {
	stride := 2 * size
	mut kernel := []f64{len: rows * stride}
	for k in 0 .. rows {
		angle := math.pi * (f64(k) + 0.5) / size
		for n in 0 .. stride {
			kernel[k * stride + n] = math.cos(angle * (f64(n) + 0.5 + size / 2))
		}
	}
	return kernel
}

fn aac_imdct(bins []f64) []f64 {
	size := bins.len
	mut time := []f64{len: 2 * size}
	kernel := match size {
		aac_frame_samples { aac_imdct_long_rows }
		aac_short_samples { aac_imdct_short_rows }
		else { []f64{} }
	}

	for k, value in bins {
		if value == 0 {
			continue
		}
		start := k * time.len
		if start < kernel.len {
			// Direct indices avoid marking the shared array allocation as sliced.
			for n in 0 .. time.len {
				time[n] += value * kernel[start + n]
			}
			continue
		}
		angle := math.pi * (f64(k) + 0.5) / size
		for n in 0 .. time.len {
			time[n] += value * math.cos(angle * (f64(n) + 0.5 + size / 2))
		}
	}
	return time
}

fn aac_windowed_imdct(spectrum AacSpectrum, previous_kbd bool) []f64 {
	short_left := if previous_kbd { aac_kbd_short } else { aac_sine_short }
	short_right := if spectrum.kbd { aac_kbd_short } else { aac_sine_short }
	if spectrum.sequence == .eight_short {
		mut time := []f64{len: aac_long_window}
		for window in 0 .. aac_short_windows {
			bin := window * aac_short_samples
			block := aac_imdct(spectrum.bins[bin..bin + aac_short_samples])
			start := aac_transition_gap + bin
			left := if window == 0 { short_left } else { short_right }
			for i in 0 .. aac_short_samples {
				time[start + i] += block[i] * left[i]
				time[start + aac_short_samples + i] += block[aac_short_samples + i] * short_right[
					aac_short_samples - 1 - i]
			}
		}
		return time
	}

	mut time := aac_imdct(spectrum.bins[..])
	if spectrum.sequence == .long_stop {
		for i in 0 .. aac_transition_gap {
			time[i] = 0
		}
		for i in 0 .. aac_short_samples {
			time[aac_transition_gap + i] *= short_left[i]
		}
	} else {
		left := if previous_kbd { aac_kbd_long } else { aac_sine_long }
		for i in 0 .. aac_frame_samples {
			time[i] *= left[i]
		}
	}
	if spectrum.sequence == .long_start {
		fade := aac_frame_samples + aac_transition_gap
		for i in 0 .. aac_short_samples {
			time[fade + i] *= short_right[aac_short_samples - 1 - i]
		}
		for i in fade + aac_short_samples .. aac_long_window {
			time[i] = 0
		}
	} else {
		right := if spectrum.kbd { aac_kbd_long } else { aac_sine_long }
		for i in 0 .. aac_frame_samples {
			time[aac_frame_samples + i] *= right[aac_frame_samples - 1 - i]
		}
	}
	return time
}
