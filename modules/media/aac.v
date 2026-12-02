module media

import math

const aac_sample_rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000,
	11025, 8000, 7350]
const aac_frame_samples = 1024
const aac_long_window = 2 * aac_frame_samples
const aac_max_sfb = 4
const aac_band_width = 4
const aac_low_bins = aac_max_sfb * aac_band_width
const max_aac_access_unit = 64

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
	if frequency >= u32(aac_sample_rates.len) || r.read(4)! != 1 || r.read(3)! != 0
		|| r.pos != config.len * 8 {
		return error('unsupported AAC frequency, layout or extensions')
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
	bins, kbd := aac_spectrum(sample.data, d.rate, d.previous_kbd)!
	mut time := [aac_long_window]f64{}
	mut has_signal := false
	// The supported bands occupy only the first 16 of 1024 transform bins.
	// The direct IMDCT sums those bins in signed-PCM units before windowing.
	for k, value in bins {
		if value == 0 {
			continue
		}
		has_signal = true
		angle := math.pi * (f64(k) + 0.5) / aac_frame_samples
		for n in 0 .. aac_long_window {
			time[n] += value * math.cos(angle * (f64(n) + 0.5 + aac_frame_samples / 2))
		}
	}
	mut pcm := []i16{len: aac_frame_samples}
	for i in 0 .. aac_frame_samples {
		mut amplitude := d.overlap[i]
		d.overlap[i] = 0
		if has_signal {
			angle := math.pi * (f64(i) + 0.5) / aac_long_window
			amplitude += time[i] * math.sin(angle)
			d.overlap[i] = time[i + aac_frame_samples] * math.cos(angle)
		}
		pcm[i] = i16(math.round(math.clamp(amplitude, -32768.0, 32767.0)))
	}
	d.previous_kbd = kbd
	return AudioFrame{
		sample_rate: d.rate
		channels:    1
		pcm:         pcm
		pts:         sample.pts
		timescale:   sample.timescale
	}
}

fn aac_spectrum(data []u8, rate int, previous_kbd bool) !([aac_low_bins]f64, bool) {
	if data.len < 4 || data.len > max_aac_access_unit {
		return error('unsupported AAC access unit size')
	}
	mut r := Bits{
		data: data
	}
	if r.read(3)! != 0 {
		return error('expected AAC single channel element')
	}
	r.read(4)! // element_instance_tag
	mut scalefactor := int(r.read(8)!) // global_gain
	if r.read(3)! != 0 { // ics_reserved_bit and ONLY_LONG_SEQUENCE
		return error('unsupported AAC window sequence')
	}
	kbd := r.read(1)! != 0
	max_sfb := int(r.read(6)!)
	if r.read(1)! != 0 {
		return error('AAC prediction is unsupported')
	}
	if max_sfb > aac_max_sfb || (max_sfb > 0 && (rate !in [44100, 48000] || kbd || previous_kbd)) {
		return error('unsupported AAC spectral bands, rate or window shape')
	}

	mut codebooks := [aac_max_sfb]u32{}
	for band := 0; band < max_sfb; {
		book := r.read(4)!
		if book !in [u32(0), 7] {
			return error('unsupported AAC section codebook')
		}
		// Long-window sections use 5-bit lengths. Even the first escape
		// increment (31) exceeds the supported number of bands.
		length := int(r.read(5)!)
		if length == 0 || length > max_sfb - band {
			return error('invalid AAC section length')
		}
		for index in band .. band + length {
			codebooks[index] = book
		}
		band += length
	}
	mut scales := [aac_max_sfb]f64{}
	for band in 0 .. max_sfb {
		if codebooks[band] == 7 {
			scalefactor += aac_scalefactor_delta(mut r)!
			if scalefactor < 0 || scalefactor > 255 {
				return error('AAC scalefactor is out of range')
			}
			scales[band] = math.pow(2.0, f64(scalefactor - 100) / 4.0) / aac_frame_samples
		}
	}
	if r.read(3)! != 0 { // pulse, TNS and gain control presence flags
		return error('unsupported AAC coding tools')
	}
	mut bins := [aac_low_bins]f64{}
	for band in 0 .. max_sfb {
		if codebooks[band] == 0 {
			continue
		}
		base := band * aac_band_width
		for offset := base; offset < base + aac_band_width; offset += 2 {
			x, y := aac_hcb7_pair(mut r)!
			bins[offset] = aac_inverse_quantize(mut r, x, scales[band])!
			bins[offset + 1] = aac_inverse_quantize(mut r, y, scales[band])!
		}
	}
	if r.read(3)! != 7 {
		return error('expected AAC end element')
	}
	r.zero_align()!
	if r.pos != data.len * 8 {
		return error('extra data after AAC end element')
	}
	return bins, kbd
}

fn aac_scalefactor_delta(mut r Bits) !int {
	if r.read(1)! == 0 {
		return 0
	}
	prefix := r.read(2)!
	if prefix == 0 {
		return -1 // 100
	}
	if prefix == 1 && r.read(1)! == 0 {
		return 1 // 1010
	}
	return error('unsupported AAC scalefactor codeword')
}

// The HCB7 subset covers magnitudes 0 through 2 in each component. Signs
// for nonzero components follow the word in coefficient order.
fn aac_hcb7_pair(mut r Bits) !(int, int) {
	mut code := u32(0)
	for length in 1 .. 8 {
		code = (code << 1) | r.read(1)!
		// A leading 1 marks the length, so 0 and longer prefixes stay distinct.
		match (u32(1) << length) | code {
			0b10 { return 0, 0 }
			0b1100 { return 1, 0 }
			0b1101 { return 0, 1 }
			0b11100 { return 1, 1 }
			0b1110100 { return 2, 1 }
			0b1110101 { return 1, 2 }
			0b1110110 { return 2, 0 }
			0b1110111 { return 0, 2 }
			0b11110010 { return 2, 2 }
			else {}
		}
	}
	return error('unsupported AAC HCB7 codeword')
}

fn aac_inverse_quantize(mut r Bits, magnitude int, scale f64) !f64 {
	if magnitude == 0 {
		return 0
	}
	sign := if r.read(1)! == 0 { 1.0 } else { -1.0 }
	return sign * math.pow(f64(magnitude), 4.0 / 3.0) * scale
}
