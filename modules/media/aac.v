module media

const aac_sample_rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000,
	11025, 8000, 7350]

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

// decode_aac covers mono AAC-LC long-window access units with zero spectral
// bands. Every accepted frame has zero transform and overlap contribution.
pub fn decode_aac(track Track, sample Sample) !AudioFrame {
	check_sample(track, sample, .aac)!
	rate := aac_rate(track.config)!
	if sample.data.len != 4 {
		return error('unsupported AAC access unit size')
	}
	mut r := Bits{
		data: sample.data
	}
	if r.read(3)! != 0 {
		return error('expected AAC single channel element')
	}
	r.read(4)! // element_instance_tag
	r.read(8)! // global_gain has no spectral coefficients to scale.
	// ics_reserved_bit, ONLY_LONG_SEQUENCE, window_shape, max_sfb, predictor.
	ics := r.read(11)!
	if ics & 0x77f != 0 {
		return error('unsupported AAC window, prediction or spectral bands')
	}
	// No pulse, TNS or gain control data. The next syntax element must be ID_END.
	if r.read(3)! != 0 || r.read(3)! != 7 {
		return error('unsupported AAC tools or additional elements')
	}
	r.zero_align()!
	return AudioFrame{
		sample_rate: rate
		channels:    1
		pcm:         []i16{len: 1024}
		pts:         sample.pts
		timescale:   sample.timescale
	}
}
