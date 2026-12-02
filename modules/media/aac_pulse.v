module media

// ZERO_HCB sets the scalefactor index to 0 (ISO/IEC 14496-3 §4.6.2.3).
const aac_zero_band_gain = 1.0 / (1 << 25)

struct AacPulse {
	bin       int
	amplitude int
}

struct AacPulses {
	entries []AacPulse
mut:
	next int
}

// ISO/IEC 14496-3 General Audio pulse_data().
fn aac_read_pulses(mut r Bits, info AacIcs, codebooks []int) !AacPulses {
	if info.sequence == .eight_short {
		return error('AAC pulse data is forbidden in short windows')
	}
	count := int(r.read(2)!) + 1
	mut band := int(r.read(6)!)
	if band >= info.band_offsets.len - 1 {
		return error('AAC pulse start band is out of range')
	}
	mut bin := info.band_offsets[band]
	mut pulses := []AacPulse{cap: count}
	for _ in 0 .. count {
		bin += int(r.read(5)!)
		amplitude := int(r.read(4)!)
		if bin >= info.window_size {
			return error('AAC pulse position exceeds the transform')
		}
		if bin >= info.band_offsets[info.max_sfb] {
			return error('AAC pulse position exceeds the coded bands')
		}
		for bin >= info.band_offsets[band + 1] {
			band++
		}
		if codebooks[band] == aac_noise_codebook {
			return error('unsupported AAC pulse target in a PNS band')
		}
		if aac_is_intensity(codebooks[band]) {
			return error('unsupported AAC pulse target in an intensity band')
		}
		pulses << AacPulse{
			bin:       bin
			amplitude: amplitude
		}
	}
	return AacPulses{
		entries: pulses
	}
}

fn (p AacPulses) before(end int) bool {
	return p.next < p.entries.len && p.entries[p.next].bin < end
}

fn (mut p AacPulses) restore(bin int, base int) !int {
	mut amplitude := 0
	for p.next < p.entries.len && p.entries[p.next].bin == bin {
		amplitude += p.entries[p.next].amplitude
		p.next++
	}
	// Repeated offsets of zero keep the same sign rule as sequential correction.
	coefficient := if base > 0 { base + amplitude } else { base - amplitude }
	if coefficient < -8191 || coefficient > 8191 {
		return error('AAC pulse-adjusted coefficient exceeds 8191')
	}
	return coefficient
}
