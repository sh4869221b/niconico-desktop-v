module media

import math

const aac_sample_rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000,
	11025, 8000, 7350]
const aac_frame_samples = 1024
const aac_long_window = 2 * aac_frame_samples
const aac_short_samples = 128
const aac_short_windows = 8
const max_aac_access_unit = 4096

pub struct AudioFrame {
pub:
	sample_rate int
	channels    int
	pcm         []i16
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

fn aac_rate(esds []u8) !int {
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
	if frequency >= u32(aac_sample_rates.len) || r.read(4)! != 1 || r.read(3)! != 0 {
		return error('unsupported AAC frequency, layout or GA configuration')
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
	return aac_sample_rates[int(frequency)]
}

// AacDecoder retains the windowed transform tail for one AAC-LC mono track.
pub struct AacDecoder {
	track Track
	rate  int
mut:
	overlap      [aac_frame_samples]f64
	previous_kbd bool
}

// new_aac_decoder starts a stream with zero overlap. Use one decoder per track
// and feed samples in decode order.
pub fn new_aac_decoder(track Track) !AacDecoder {
	if track.codec != .aac || track.id == 0 || track.timescale == 0 {
		return error('invalid AAC track')
	}
	return AacDecoder{
		track: track
		rate:  aac_rate(track.config)!
	}
}

// reset clears overlap and window history at a seek or discontinuity.
pub fn (mut d AacDecoder) reset() {
	d.overlap = [aac_frame_samples]f64{}
	d.previous_kbd = false
}

// decode_aac decodes one access unit with zero initial overlap. For a
// continuous stream, keep an AacDecoder to overlap consecutive frames.
pub fn decode_aac(track Track, sample Sample) !AudioFrame {
	mut decoder := new_aac_decoder(track)!
	return decoder.decode(sample)
}

// decode emits 1024 signed PCM samples. Rejected access units leave the
// decoder state intact so the caller can retry or reset at a discontinuity.
pub fn (mut d AacDecoder) decode(sample Sample) !AudioFrame {
	check_sample(d.track, sample, .aac)!
	spectrum := aac_spectrum(sample.data, d.rate)!
	time := aac_windowed_imdct(spectrum, d.previous_kbd)
	mut pcm := []i16{len: aac_frame_samples}
	for i in 0 .. aac_frame_samples {
		amplitude := time[i] + d.overlap[i]
		pcm[i] = i16(math.round(math.clamp(amplitude, -32768.0, 32767.0)))
		d.overlap[i] = time[i + aac_frame_samples]
	}
	d.previous_kbd = spectrum.kbd
	return AudioFrame{
		sample_rate: d.rate
		channels:    1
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
	sequence AacWindowSequence
	kbd      bool
mut:
	bins [aac_frame_samples]f64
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
		if r.read(4)! != 0 { // EXT_FILL, including FFmpeg's encoder identification
			return error('unsupported AAC fill extension')
		}
		remaining := bytes * 8 - 4
		if remaining > r.data.len * 8 - r.pos {
			return error('truncated AAC fill payload')
		}
		r.pos += remaining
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

fn aac_section_data(mut r Bits, info AacIcs) ![]int {
	len_bits := if info.sequence == .eight_short { 3 } else { 5 }
	escape := (1 << len_bits) - 1
	mut codebooks := []int{len: info.group_lengths.len * info.max_sfb}
	for group in 0 .. info.group_lengths.len {
		for band := 0; band < info.max_sfb; {
			book := int(r.read(4)!)
			if book > 11 {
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
	for band, book in codebooks {
		if book == 0 {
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

fn aac_spectrum(data []u8, rate int) !AacSpectrum {
	if data.len < 4 || data.len > max_aac_access_unit {
		return error('unsupported AAC access unit size')
	}
	mut r := Bits{
		data: data
	}
	if aac_next_element(mut r)! != 0 {
		return error('expected AAC single channel element')
	}
	r.read(4)! // element_instance_tag
	gain := int(r.read(8)!)
	info := aac_ics(mut r, rate)!
	codebooks := aac_section_data(mut r, info)!
	scales := aac_scalefactors(mut r, codebooks, gain, info.window_size)!
	if r.read(3)! != 0 { // pulse, TNS and gain control presence flags
		return error('unsupported AAC coding tools')
	}
	mut spectrum := AacSpectrum{
		sequence: info.sequence
		kbd:      info.kbd
	}
	mut group_base := 0
	for group, length in info.group_lengths {
		for band in 0 .. info.max_sfb {
			index := group * info.max_sfb + band
			book := codebooks[index]
			if book == 0 {
				continue
			}
			count := if book <= 4 { 4 } else { 2 }
			start, end := info.band_offsets[band], info.band_offsets[band + 1]
			for window in group_base .. group_base + length {
				base := window * info.window_size
				for bin := start; bin < end; bin += count {
					values := aac_spectral_tuple(mut r, book, count)!
					for i in 0 .. count {
						coefficient := values[i]
						sign := if coefficient < 0 { -1.0 } else { 1.0 }
						spectrum.bins[base + bin + i] = sign * math.pow(f64(math.abs(coefficient)),
							4.0 / 3.0) * scales[index]
					}
				}
			}
		}
		group_base += length
	}
	if aac_next_element(mut r)! != 7 {
		return error('expected AAC end element')
	}
	r.zero_align()!
	if r.pos != data.len * 8 {
		return error('extra data after AAC end element')
	}
	return spectrum
}
