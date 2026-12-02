module media

const max_avc_sample = 4 * 1024 * 1024
const max_macroblocks = 8160

pub struct VideoFrame {
pub:
	width     int
	height    int
	y         []u8
	cb        []u8
	cr        []u8
	pts       i64
	timescale u32
}

struct Sps {
	id         u32
	frame_bits int
	poc_bits   int
	mb_width   int
	mb_height  int
}

struct Pps {
	id              u32
	initial_qp      int
	deblocking_flag bool
}

fn nal_rbsp(nal []u8, nal_type u8) ![]u8 {
	if nal.len < 2 || nal[0] & 0x80 != 0 || nal[0] & 0x60 == 0 || nal[0] & 0x1f != nal_type {
		return error('unsupported or invalid AVC NAL unit')
	}
	mut rbsp := []u8{cap: nal.len - 1}
	mut zeros := 0
	for pos in 1 .. nal.len {
		byte := nal[pos]
		if zeros == 2 && byte <= 3 {
			if byte != 3 || pos + 1 == nal.len || nal[pos + 1] > 3 {
				return error('invalid AVC emulation-prevention byte')
			}
			zeros = 0
			continue
		}
		rbsp << byte
		zeros = if byte == 0 { zeros + 1 } else { 0 }
	}
	return rbsp
}

fn avc_sps(nal []u8, compatibility u8, level u8) !Sps {
	mut r := Bits{
		data: nal_rbsp(nal, 7)!
	}
	if r.read(8)! != 66 || r.read(8)! != compatibility || compatibility & 3 != 0
		|| r.read(8)! != level {
		return error('unsupported or inconsistent AVC sequence profile')
	}
	id := r.ue()!
	frame_bits_minus_four := r.ue()!
	poc_type := r.ue()!
	mut poc_bits := 0
	if poc_type == 0 {
		poc_minus_four := r.ue()!
		if poc_minus_four > 12 {
			return error('invalid AVC picture order count length')
		}
		poc_bits = int(poc_minus_four) + 4
	} else if poc_type != 2 {
		return error('unsupported AVC picture order count type')
	}
	if id > 31 || frame_bits_minus_four > 12 || r.ue()! > 16 || r.read(1)! != 0 {
		return error('unsupported AVC frame number or references')
	}
	width := r.ue()! + 1
	height := r.ue()! + 1
	if width > 120 || height > 68 || width * height > max_macroblocks || r.read(1)! != 1 {
		return error('unsupported AVC picture dimensions or interlace')
	}
	r.read(1)! // direct_8x8_inference_flag applies to inter prediction.
	if r.read(1)! != 0 || r.read(1)! != 0 {
		return error('unsupported AVC cropping or VUI')
	}
	r.trailing_rbsp()!
	return Sps{
		id:         id
		frame_bits: int(frame_bits_minus_four) + 4
		poc_bits:   poc_bits
		mb_width:   int(width)
		mb_height:  int(height)
	}
}

fn avc_pps(nal []u8, sps Sps) !Pps {
	mut r := Bits{
		data: nal_rbsp(nal, 8)!
	}
	id := r.ue()!
	if id > 255 || r.ue()! != sps.id || r.read(2)! != 0 || r.ue()! != 0 {
		return error('unsupported AVC picture parameters or slice groups')
	}
	if r.ue()! > 31 || r.ue()! > 31 || r.read(3)! != 0 {
		return error('unsupported AVC reference defaults')
	}
	qp := r.se()!
	qs := r.se()!
	chroma_qp := r.se()!
	if qp < -26 || qp > 25 || qs < -26 || qs > 25 || chroma_qp < -12 || chroma_qp > 12 {
		return error('invalid AVC quantization parameters')
	}
	deblocking := r.read(1)! != 0
	if r.read(2)! != 0 {
		return error('unsupported AVC intra constraints or redundant pictures')
	}
	r.trailing_rbsp()!
	return Pps{
		id:              id
		initial_qp:      26 + qp
		deblocking_flag: deblocking
	}
}

fn avc_config(data []u8) !(int, Sps, Pps) {
	if data.len > 65536 {
		return error('AVC configuration exceeds size limit')
	}
	mut r := Bytes{
		data: data
	}
	if r.read_u8()! != 1 || r.read_u8()! != 66 {
		return error('only AVC Baseline configuration is supported')
	}
	compatibility := r.read_u8()!
	level := r.read_u8()!
	length := r.read_u8()!
	if length & 0xfc != 0xfc || (length & 3) == 2 || r.read_u8()! != 0xe1 {
		return error('unsupported AVC NAL length or SPS count')
	}
	sps_length := r.read_u16()!
	sps := avc_sps(r.take(int(sps_length))!, compatibility, level)!
	if r.read_u8()! != 1 {
		return error('expected one AVC PPS')
	}
	pps_length := r.read_u16()!
	pps := avc_pps(r.take(int(pps_length))!, sps)!
	if r.pos != data.len {
		return error('unexpected AVC configuration data')
	}
	return int(length & 3) + 1, sps, pps
}

fn avc_slice_header(mut r Bits, sps Sps, pps Pps) ! {
	first_mb := r.ue()!
	slice_type := r.ue()!
	if first_mb != 0 || slice_type !in [u32(2), 7] || r.ue()! != pps.id
		|| r.read(sps.frame_bits)! != 0 || r.ue()! > 65535 {
		return error('unsupported AVC IDR slice header')
	}
	r.read(sps.poc_bits)!
	r.read(2)! // IDR reference marking flags.
	qp := pps.initial_qp + r.se()!
	if qp < 0 || qp > 51 {
		return error('invalid AVC slice quantization parameter')
	}
	if !pps.deblocking_flag || r.ue()! != 1 {
		return error('AVC deblocking must be disabled for this decoder')
	}
}

fn pcm_plane(mut r Bits, mut plane []u8, mb_x int, mb_y int, edge int, stride int) {
	for row in 0 .. edge {
		start := (mb_y * edge + row) * stride + mb_x * edge
		for col in 0 .. edge {
			plane[start + col] = r.data[r.pos / 8 + col]
		}
		r.pos += edge * 8
	}
}

fn check_sample(track Track, sample Sample, codec Codec) ! {
	if track.codec != codec || track.id == 0 || track.id != sample.track_id || track.timescale == 0
		|| track.timescale != sample.timescale {
		return error('media sample and track do not match')
	}
}

// decode_avc decodes one progressive Baseline, 8-bit 4:2:0 IDR access unit
// containing one I_PCM-only slice with deblocking disabled.
pub fn decode_avc(track Track, sample Sample) !VideoFrame {
	check_sample(track, sample, .avc)!
	if !sample.sync || sample.data.len > max_avc_sample {
		return error('AVC sample is not a supported sync sample')
	}
	length_size, sps, pps := avc_config(track.config)!
	mut length := u32(0)
	if sample.data.len < length_size {
		return error('truncated AVC NAL length')
	}
	for byte in sample.data[..length_size] {
		length = (length << 8) | u32(byte)
	}
	if length != u32(sample.data.len - length_size) {
		return error('expected one complete AVC slice NAL')
	}
	mut r := Bits{
		data: nal_rbsp(sample.data[length_size..], 5)!
	}
	avc_slice_header(mut r, sps, pps)!
	blocks := sps.mb_width * sps.mb_height
	if r.data.len - r.pos / 8 < blocks * 384 {
		return error('truncated AVC I_PCM picture')
	}
	width := sps.mb_width * 16
	height := sps.mb_height * 16
	mut y := []u8{len: blocks * 256}
	mut cb := []u8{len: blocks * 64}
	mut cr := []u8{len: blocks * 64}
	for row in 0 .. sps.mb_height {
		for col in 0 .. sps.mb_width {
			if r.ue()! != 25 {
				return error('only AVC I_PCM macroblocks are supported')
			}
			r.zero_align()!
			if r.data.len - r.pos / 8 < 384 {
				return error('truncated AVC I_PCM macroblock')
			}
			pcm_plane(mut r, mut y, col, row, 16, width)
			pcm_plane(mut r, mut cb, col, row, 8, width / 2)
			pcm_plane(mut r, mut cr, col, row, 8, width / 2)
		}
	}
	r.trailing_rbsp()!
	return VideoFrame{
		width:     width
		height:    height
		y:         y
		cb:        cb
		cr:        cr
		pts:       sample.pts
		timescale: sample.timescale
	}
}
