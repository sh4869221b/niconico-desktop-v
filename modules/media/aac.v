module media

import math

const aac_sample_rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000,
	11025, 8000, 7350]
const aac_frame_samples = 1024
const aac_long_window = 2 * aac_frame_samples
const aac_short_samples = 128
const aac_short_windows = 8
const max_aac_access_unit = 4096
// Reserve headroom for the longest IMDCT sum and its overlap-add.
const aac_spectral_bin_limit = math.max_f64 / (4.0 * aac_frame_samples)

pub struct AudioFrame {
pub:
	sample_rate int
	channels    int
	pcm         []i16 // Stereo samples are interleaved left, right.
	pts         i64
	timescale   u32
}

fn (mut r Bytes) descriptor(tag u8) ![]u8 {
	if r.read_u8()! != tag {
		return error('unexpected MPEG-4 descriptor type')
	}
	mut length := u32(0)
	for _ in 0 .. 4 {
		byte := r.read_u8()!
		length = (length << 7) | u32(byte & 0x7f)
		if byte & 0x80 == 0 {
			return r.take(int(length))
		}
	}
	return error('invalid MPEG-4 descriptor length')
}

struct AacConfig {
	rate     int
	channels int
	program  ?AacProgram
}

fn aac_config(esds []u8) !AacConfig {
	if esds.len > 65536 {
		return error('AAC configuration exceeds size limit')
	}
	mut box := Bytes{
		data: esds
	}
	if box.read_u32()! != 0 {
		return error('unsupported MP4 esds version or flags')
	}
	mut es := Bytes{
		data: box.descriptor(3)!
	}
	es.read_u16()!
	if es.read_u8()! & 0xe0 != 0 || box.pos != box.data.len {
		return error('unsupported MPEG-4 elementary stream options')
	}
	mut decoder := Bytes{
		data: es.descriptor(4)!
	}
	if decoder.read_u8()! != 0x40 || decoder.read_u8()! != 0x15 {
		return error('expected MPEG-4 audio stream')
	}
	decoder.take(11)!
	config := decoder.descriptor(5)!
	sl := es.descriptor(6)!
	if decoder.pos != decoder.data.len || es.pos != es.data.len || sl.len != 1 || sl[0] != 2 {
		return error('unsupported MPEG-4 decoder configuration')
	}
	mut r := Bits{
		data: config
	}
	if r.read(5)! != 2 {
		return error('only AAC-LC is supported')
	}
	frequency := r.read(4)!
	channel_config := int(r.read(4)!)
	if frequency >= u32(aac_sample_rates.len) || channel_config > 2 {
		return error('unsupported AAC frequency or channel configuration')
	}
	if r.read(1)! != 0 {
		return error('unsupported AAC 960-sample frame configuration')
	}
	if r.read(2)! != 0 {
		return error('unsupported AAC core coder dependency or GA extension')
	}
	rate := aac_sample_rates[frequency]
	mut channels := channel_config
	mut program := ?AacProgram(none)
	if channel_config == 0 {
		layout := aac_read_pce(mut r, rate)!
		channels = layout.channels
		program = layout
	}
	if channels == 2 && rate !in [44100, 48000] {
		return error('unsupported AAC stereo sample rate')
	}
	if r.pos != config.len * 8 {
		// Some MP4 muxers explicitly signal that SBR is absent.
		if r.read(11)! != 0x2b7 || r.read(5)! != 5 || r.read(1)! != 0 {
			return error('unsupported AAC sync extension')
		}
		r.zero_align()!
		if r.pos != config.len * 8 {
			return error('extra data after AAC sync extension')
		}
	}
	return AacConfig{
		rate:     rate
		channels: channels
		program:  program
	}
}

struct AacChannelState {
mut:
	overlap      [aac_frame_samples]f64
	previous_kbd bool
}

// AacDecoder retains an independent transform tail per channel of one track.
pub struct AacDecoder {
	track  Track
	config AacConfig
mut:
	channel_state [2]AacChannelState
	pns_rng       AacPnsRng
	audio_tag     ?u32
}

// new_aac_decoder starts a stream with zero overlap. Use one decoder per track
// and feed samples in decode order.
pub fn new_aac_decoder(track Track) !AacDecoder {
	if track.codec != .aac || track.id == 0 || track.timescale == 0 {
		return error('invalid AAC track')
	}
	return AacDecoder{
		track:  track
		config: aac_config(track.config)!
	}
}

// reset clears the audio tag, overlap and window history and restarts the noise generator.
pub fn (mut d AacDecoder) reset() {
	d.channel_state = [2]AacChannelState{}
	d.pns_rng = AacPnsRng{}
	d.audio_tag = none
}

// decode_aac decodes one access unit with zero initial overlap. For a
// continuous stream, keep an AacDecoder to overlap consecutive frames.
pub fn decode_aac(track Track, sample Sample) !AudioFrame {
	mut decoder := new_aac_decoder(track)!
	return decoder.decode(sample)
}

// decode emits 1024 signed PCM samples per channel. Rejected access units leave the
// decoder state intact so the caller can retry or reset at a discontinuity.
pub fn (mut d AacDecoder) decode(sample Sample) !AudioFrame {
	return d.decode_unit(sample, true)
}

fn (mut d AacDecoder) decode_unit(sample Sample, allow_pns bool) !AudioFrame {
	check_sample(d.track, sample, .aac)!
	mut unit := aac_access_unit(sample.data, d.config)!
	if !allow_pns {
		for channel in 0 .. d.config.channels {
			if unit.spectra[channel].pns.gains.len != 0 {
				return error('split VOD seek cannot restore AAC PNS state')
			}
		}
	}
	if tag := d.audio_tag {
		if tag != unit.audio_tag {
			return error('AAC audio element tag changed between access units')
		}
	}
	// M/S arithmetic has restored ordinary L/R bands. Apply PNS, intensity
	// stereo and TNS before committing either overlap or RNG state.
	mut rng := d.pns_rng
	unit.apply_pns(mut rng)
	unit.apply_intensity()!
	for channel in 0 .. d.config.channels {
		unit.spectra[channel].apply_tns()!
	}
	frame := d.synthesize(unit, sample)
	d.pns_rng = rng
	d.audio_tag = unit.audio_tag
	return frame
}

fn (mut d AacDecoder) synthesize(unit AacAccessUnit, sample Sample) AudioFrame {
	channels := d.config.channels
	mut pcm := []i16{len: aac_frame_samples * channels}
	for channel in 0 .. channels {
		spectrum := unit.spectra[channel]
		mut state := &d.channel_state[channel]
		time := aac_windowed_imdct(spectrum, state.previous_kbd)
		for i in 0 .. aac_frame_samples {
			amplitude := time[i] + state.overlap[i]
			pcm[i * channels + channel] = i16(math.round(math.clamp(amplitude, -32768.0,
				32767.0)))
			state.overlap[i] = time[i + aac_frame_samples]
		}
		state.previous_kbd = spectrum.kbd
	}
	return AudioFrame{
		sample_rate: d.config.rate
		channels:    channels
		pcm:         pcm
		pts:         sample.pts
		timescale:   sample.timescale
	}
}

enum AacWindowSequence {
	only_long
	long_start
	eight_short
	long_stop
}

struct AacIcs {
	sequence      AacWindowSequence
	kbd           bool
	max_sfb       int
	band_offsets  []int
	window_size   int
	group_lengths []int
}

struct AacSpectrum {
	sequence    AacWindowSequence
	kbd         bool
	info        AacIcs
	tns_filters []AacTnsFilter
mut:
	bins            [aac_frame_samples]f64
	pns             AacPnsBands
	intensity_gains []f64
}

struct AacAccessUnit {
	ms_mode u32
	ms_mask []bool
mut:
	spectra   [2]AacSpectrum
	audio_tag u32
}

fn aac_next_element(mut r Bits) !u32 {
	for {
		element := r.read(3)!
		if element != 6 { // ID_FIL
			return element
		}
		mut bytes := int(r.read(4)!)
		if bytes == 15 {
			bytes += int(r.read(8)!) - 1
		}
		if bytes == 0 {
			continue
		}
		payload_bits := bytes * 8
		if payload_bits > r.data.len * 8 - r.pos {
			return error('truncated AAC fill payload')
		}
		extension := r.read(4)!
		// EXT_FILL and reserved type 5 consume the rest of this FIL.
		// Recognized audio extensions such as SBR require their own decoder.
		if extension != 0 && extension != 5 {
			return error('unsupported AAC fill extension type ${extension}')
		}
		r.pos += payload_bits - 4
	}
	return error('missing AAC element')
}

fn aac_ics(mut r Bits, rate int) !AacIcs {
	if r.read(1)! != 0 {
		return error('invalid AAC reserved ICS bit')
	}
	sequence := match r.read(2)! {
		0 { AacWindowSequence.only_long }
		1 { AacWindowSequence.long_start }
		2 { AacWindowSequence.eight_short }
		else { AacWindowSequence.long_stop }
	}
	kbd := r.read(1)! != 0
	is_short := sequence == .eight_short
	max_sfb := int(r.read(if is_short { 4 } else { 6 })!)
	band_offsets := if is_short { aac_short_band_offsets } else { aac_long_band_offsets }
	if max_sfb >= band_offsets.len {
		return error('invalid AAC scalefactor band count')
	}
	if rate !in [44100, 48000] && (max_sfb != 0 || sequence != .only_long) {
		return error('unsupported AAC sample rate for coded bands or window sequence')
	}
	mut group_lengths := [1]
	if is_short {
		grouping := r.read(7)!
		for bit := 6; bit >= 0; bit-- {
			if (grouping >> bit) & 1 == 0 {
				group_lengths << 1
			} else {
				group_lengths[group_lengths.len - 1]++
			}
		}
	} else if r.read(1)! != 0 {
		return error('AAC prediction is unsupported')
	}
	return AacIcs{
		sequence:      sequence
		kbd:           kbd
		max_sfb:       max_sfb
		band_offsets:  band_offsets
		window_size:   if is_short { aac_short_samples } else { aac_frame_samples }
		group_lengths: group_lengths
	}
}

fn aac_section_data(mut r Bits, info AacIcs, allow_intensity bool) ![]int {
	len_bits := if info.sequence == .eight_short { 3 } else { 5 }
	escape := (1 << len_bits) - 1
	mut codebooks := []int{len: info.group_lengths.len * info.max_sfb}
	for group in 0 .. info.group_lengths.len {
		for band := 0; band < info.max_sfb; {
			book := int(r.read(4)!)
			if book > 11 && book != aac_noise_codebook && !(allow_intensity
				&& aac_is_intensity(book)) {
				return error('unsupported AAC section codebook ${book}')
			}
			mut length := 0
			for {
				increment := int(r.read(len_bits)!)
				length += increment
				if length > info.max_sfb - band {
					return error('invalid AAC section length')
				}
				if increment != escape {
					break
				}
			}
			if length == 0 {
				return error('empty AAC section')
			}
			for index in band .. band + length {
				codebooks[group * info.max_sfb + index] = book
			}
			band += length
		}
	}
	return codebooks
}

fn aac_huffman_symbol(mut r Bits, book int) !int {
	edges := aac_huffman_edges[book]
	mut node := 0
	for _ in 0 .. 19 {
		edge := int(edges[node * 2 + int(r.read(1)!)])
		if edge < 0 {
			return -1 - edge
		}
		node = edge
	}
	return error('invalid AAC Huffman code')
}

fn aac_scalefactors(mut r Bits, codebooks []int, gain int, window_size int) ![]f64 {
	mut scales := []f64{len: codebooks.len}
	mut factor := gain
	mut position := 0
	mut noise_energy := gain - 90
	mut first_noise := true
	for band, book in codebooks {
		if book == 0 {
			continue
		}
		if aac_is_intensity(book) {
			position += aac_huffman_symbol(mut r, 0)! - 60
			if position < -155 || position > 100 {
				return error('unsupported AAC intensity position')
			}
			polarity := if book == aac_intensity_in_phase { 1.0 } else { -1.0 }
			scales[band] = polarity * math.pow(0.5, f64(position) / 4.0)
			continue
		}
		if book == aac_noise_codebook {
			if first_noise {
				noise_energy += int(r.read(9)!) - 256
				first_noise = false
			} else {
				noise_energy += aac_huffman_symbol(mut r, 0)! - 60
			}
			// The PNS exponent uses noise energy directly. As with IQ, fold
			// the IMDCT's 1/N normalization into the amplitude.
			amplitude := math.pow(2.0, f64(noise_energy) / 4.0) / window_size
			if !math.is_finite(amplitude) || amplitude <= 0 || amplitude > aac_spectral_bin_limit {
				return error('AAC PNS energy cannot be represented')
			}
			scales[band] = amplitude
			continue
		}
		factor += aac_huffman_symbol(mut r, 0)! - 60
		if factor < 0 || factor > 255 {
			return error('AAC scalefactor is out of range')
		}
		scales[band] = math.pow(2.0, f64(factor - 100) / 4.0) / window_size
	}
	return scales
}

fn aac_escape_magnitude(mut r Bits) !int {
	mut bits := 4
	for r.read(1)! != 0 {
		bits++
		if bits > 12 {
			return error('AAC escape magnitude exceeds 8191')
		}
	}
	return (1 << bits) + int(r.read(bits)!)
}

fn aac_spectral_tuple(mut r Bits, book int, count int) ![4]int {
	radix := match book {
		1...4 { 3 }
		5, 6 { 9 }
		7, 8 { 8 }
		9, 10 { 13 }
		else { 17 }
	}
	signed := book in [1, 2, 5, 6]
	bias := if signed { radix / 2 } else { 0 }
	mut symbol := aac_huffman_symbol(mut r, book)!
	mut values := [4]int{}
	for i := count - 1; i >= 0; i-- {
		values[i] = symbol % radix - bias
		symbol /= radix
	}
	if !signed {
		// All sign bits precede any escape suffix.
		for i in 0 .. count {
			if values[i] != 0 && r.read(1)! != 0 {
				values[i] = -values[i]
			}
		}
	}
	if book == 11 {
		for i in 0 .. count {
			if math.abs(values[i]) == 16 {
				sign := if values[i] < 0 { -1 } else { 1 }
				values[i] = sign * aac_escape_magnitude(mut r)!
			}
		}
	}
	return values
}

fn aac_access_unit(data []u8, config AacConfig) !AacAccessUnit {
	if data.len < 4 || data.len > max_aac_access_unit {
		return error('unsupported AAC access unit size')
	}
	mut r := Bits{
		data: data
	}
	mut seen_audio := false
	mut unit := AacAccessUnit{}
	for {
		element := aac_next_element(mut r)!
		match element {
			0, 1 { // ID_SCE, ID_CPE
				if seen_audio || int(element) + 1 != config.channels {
					return error('AAC audio element does not match the channel configuration')
				}
				tag := r.read(4)!
				if program := config.program {
					if tag != program.audio_tag {
						return error('AAC audio element tag does not match the program configuration')
					}
				}
				if element == 1 {
					unit = aac_channel_pair(mut r, config.rate)!
				} else {
					unit.spectra[0] = aac_channel_spectrum(mut r, config.rate, none, false)!
				}
				unit.audio_tag = tag
				seen_audio = true
			}
			4 { // ID_DSE
				program := config.program or { return error('undeclared AAC data stream element') }
				aac_read_dse(mut r, program.data_tags)!
			}
			5 { // ID_PCE
				if r.pos != 3 {
					return error('AAC program configuration must be the first element')
				}
				program := config.program or {
					return error('unexpected in-band AAC program configuration')
				}

				if aac_read_pce(mut r, config.rate)! != program {
					return error('conflicting in-band AAC program configuration')
				}
			}
			7 {
				break
			} // ID_END
			else {
				return error('unsupported AAC access unit element')
			}
		}
	}
	if !seen_audio {
		return error('missing AAC audio element')
	}
	r.zero_align()!
	if r.pos != data.len * 8 {
		return error('extra data after AAC end element')
	}
	return unit
}

fn aac_channel_pair(mut r Bits, rate int) !AacAccessUnit {
	mut common_info := ?AacIcs(none)
	mut mode := u32(0)
	mut ms_used := []bool{}
	if r.read(1)! != 0 { // common_window
		info := aac_ics(mut r, rate)!
		common_info = info
		// Mode 0 uses L/R, mode 1 signals each band's choice, mode 2 uses M/S throughout.
		mode = r.read(2)!
		if mode == 3 {
			return error('reserved AAC mid/side mask mode')
		}
		if mode != 0 {
			for _ in 0 .. info.group_lengths.len * info.max_sfb {
				ms_used << (mode == 2 || r.read(1)! != 0)
			}
		}
	}
	mut unit := AacAccessUnit{
		ms_mode: mode
		ms_mask: ms_used
	}
	unit.spectra[0] = aac_channel_spectrum(mut r, rate, common_info, false)!
	unit.spectra[1] = aac_channel_spectrum(mut r, rate, common_info, common_info != none)!
	if info := common_info {
		if ms_used.len != 0 {
			unit.apply_mid_side(info, ms_used)
		}
	}
	return unit
}

fn (mut unit AacAccessUnit) apply_mid_side(info AacIcs, mask []bool) {
	intensity := unit.spectra[1].intensity_gains
	mut group_base := 0
	for group, length in info.group_lengths {
		for band in 0 .. info.max_sfb {
			index := group * info.max_sfb + band
			if !mask[index] || unit.spectra[0].pns.gain_at(index) > 0
				|| unit.spectra[1].pns.gain_at(index) > 0
				|| (index < intensity.len && intensity[index] != 0) {
				continue
			}
			start, end := info.band_offsets[band], info.band_offsets[band + 1]
			for window in group_base .. group_base + length {
				base := window * info.window_size
				for i in base + start .. base + end {
					mid, side := unit.spectra[0].bins[i], unit.spectra[1].bins[i]
					unit.spectra[0].bins[i] = mid + side
					unit.spectra[1].bins[i] = mid - side
				}
			}
		}
		group_base += length
	}
}

fn aac_channel_spectrum(mut r Bits, rate int, common_info ?AacIcs, allow_intensity bool) !AacSpectrum {
	gain := int(r.read(8)!)
	info := common_info or { aac_ics(mut r, rate)! }
	codebooks := aac_section_data(mut r, info, allow_intensity)!
	scales := aac_scalefactors(mut r, codebooks, gain, info.window_size)!
	mut pulses := if r.read(1)! != 0 {
		aac_read_pulses(mut r, info, codebooks)!
	} else {
		AacPulses{}
	}
	tns_filters := if r.read(1)! != 0 { aac_read_tns(mut r, info, rate)! } else { []AacTnsFilter{} }
	if r.read(1)! != 0 {
		return error('unsupported AAC gain control')
	}
	mut spectrum := AacSpectrum{
		sequence:    info.sequence
		kbd:         info.kbd
		info:        info
		tns_filters: tns_filters
	}
	if aac_intensity_in_phase in codebooks || aac_intensity_out_of_phase in codebooks {
		spectrum.intensity_gains = []f64{len: codebooks.len}
	}
	mut noise_gains := if aac_noise_codebook in codebooks {
		[]f64{len: codebooks.len}
	} else {
		[]f64{}
	}
	mut group_base := 0
	for group, length in info.group_lengths {
		for band in 0 .. info.max_sfb {
			index := group * info.max_sfb + band
			book := codebooks[index]
			start, end := info.band_offsets[band], info.band_offsets[band + 1]
			if book == 0 {
				for pulses.before(end) {
					bin := pulses.entries[pulses.next].bin
					coefficient := pulses.restore(bin, 0)!
					spectrum.bins[bin] = aac_inverse_quantize(coefficient, aac_zero_band_gain / f64(info.window_size))
				}
				continue
			}
			if book == aac_noise_codebook {
				noise_gains[index] = scales[index]
				continue
			}
			if aac_is_intensity(book) {
				spectrum.intensity_gains[index] = scales[index]
				continue
			}
			count := if book <= 4 { 4 } else { 2 }
			for window in group_base .. group_base + length {
				base := window * info.window_size
				for bin := start; bin < end; bin += count {
					mut values := aac_spectral_tuple(mut r, book, count)!
					// Pulse positions are ordered and belong to one long window.
					for pulses.before(bin + count) {
						target := pulses.entries[pulses.next].bin
						index_in_tuple := target - bin
						values[index_in_tuple] = pulses.restore(target, values[index_in_tuple])!
					}
					for i in 0 .. count {
						spectrum.bins[base + bin + i] = aac_inverse_quantize(values[i],
							scales[index])
					}
				}
			}
		}
		group_base += length
	}
	spectrum.pns = AacPnsBands{
		gains: noise_gains
	}
	return spectrum
}

@[inline]
fn aac_inverse_quantize(coefficient int, scale f64) f64 {
	sign := if coefficient < 0 { -1.0 } else { 1.0 }
	return sign * math.pow(f64(math.abs(coefficient)), 4.0 / 3.0) * scale
}
