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
	id            u32
	level         u8
	compatibility u8
	motion        AvcMotionPolicy
	frame_bits    int
	poc_bits      int
	max_refs      u32
	direct_8x8    bool
	mb_width      int
	mb_height     int
	crop          AvcCrop
}

// Progressive, 8-bit 4:2:0 offsets in chroma samples (H.264 §7.4.2.1.1).
struct AvcCrop {
	left   int
	right  int
	top    int
	bottom int
}

fn avc_read_crop(mut r Bits, chroma_width u32, chroma_height u32) !AvcCrop {
	left := r.ue()!
	right := r.ue()!
	top := r.ue()!
	bottom := r.ue()!
	if left >= chroma_width || right >= chroma_width - left || top >= chroma_height
		|| bottom >= chroma_height - top {
		return error('invalid AVC picture cropping')
	}
	return AvcCrop{
		left:   int(left)
		right:  int(right)
		top:    int(top)
		bottom: int(bottom)
	}
}

struct Pps {
	id                 u32
	initial_qp         int
	l0_default         u32
	l1_default         u32
	chroma_qp_offset   int
	deblocking_flag    bool
	cabac              bool
	weighted_pred      bool
	weighted_bipred    u32
	bottom_poc_present bool
	transform8x8       bool
	constrained_intra  bool
}

fn nal_rbsp(nal []u8, nal_type u8) ![]u8 {
	if nal.len < 2 || nal[0] & 0x80 != 0 || nal[0] & 0x60 == 0 || nal[0] & 0x1f != nal_type {
		return error('unsupported or invalid AVC NAL unit')
	}
	return avc_unescape_rbsp(nal[1..], false)
}

// 7.4.1.1. A final emulation-prevention byte may wrap a CABAC zero word.
fn avc_unescape_rbsp(ebsp []u8, cabac bool) ![]u8 {
	mut rbsp := []u8{cap: ebsp.len}
	mut zeros := 0
	for pos, byte in ebsp {
		if zeros == 2 && byte <= 3 {
			last := pos + 1 == ebsp.len
			if byte != 3 || (last && !cabac) || (!last && ebsp[pos + 1] > 3) {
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

fn avc_sps(nal []u8, profile u8, compatibility u8, level u8) !Sps {
	mut r := Bits{
		data: nal_rbsp(nal, 7)!
	}
	if r.read(8)! != profile || r.read(8)! != compatibility || compatibility & 3 != 0
		|| r.read(8)! != level {
		return error('unsupported or inconsistent AVC sequence profile')
	}
	id := r.ue()!
	if profile == 100 {
		// High profile extension: progressive 8-bit 4:2:0 and flat matrices.
		if r.ue()! != 1 || r.ue()! != 0 || r.ue()! != 0 || r.read(2)! != 0 {
			return error('unsupported High AVC chroma, bit depth or scaling')
		}
	}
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
	max_refs := r.ue()!
	if id > 31 || frame_bits_minus_four > 12 || max_refs > 16 || r.read(1)! != 0 {
		return error('unsupported AVC frame number or references')
	}
	width := r.ue()! + 1
	height := r.ue()! + 1
	if width > 120 || height > 68 || width * height > max_macroblocks || r.read(1)! != 1 {
		return error('unsupported AVC picture dimensions or interlace')
	}
	direct_8x8 := r.read(1)! != 0
	mut crop := AvcCrop{}
	if r.read(1)! != 0 {
		if profile != 100 {
			return error('unsupported Baseline AVC cropping')
		}
		crop = avc_read_crop(mut r, width * 8, height * 8)!
	}
	motion := if r.read(1)! != 0 { avc_vui(mut r, max_refs)! } else { AvcMotionPolicy{} }
	r.trailing_rbsp()!
	return Sps{
		id:            id
		level:         level
		compatibility: compatibility
		motion:        motion
		frame_bits:    int(frame_bits_minus_four) + 4
		poc_bits:      poc_bits
		max_refs:      max_refs
		direct_8x8:    direct_8x8
		mb_width:      int(width)
		mb_height:     int(height)
		crop:          crop
	}
}

// E.1.1 and E.2.1. Keep the bitstream restrictions relevant to P prediction.
fn avc_vui(mut r Bits, max_refs u32) !AvcMotionPolicy {
	if r.read(1)! != 0 {
		aspect := r.read(8)!
		if aspect == 255 {
			r.read(32)! // extended sample aspect ratio
		}
	}
	if r.read(1)! != 0 {
		r.read(1)! // overscan
	}
	if r.read(1)! != 0 {
		r.read(4)! // video format and full range flag
		if r.read(1)! != 0 {
			r.read(24)! // colour primaries, transfer function and matrix
		}
	}
	if r.read(1)! != 0 {
		if r.ue()! > 5 || r.ue()! > 5 {
			return error('invalid AVC VUI chroma sample location')
		}
	}
	if r.read(1)! != 0 {
		if r.read(32)! == 0 || r.read(32)! == 0 {
			return error('invalid AVC VUI timing')
		}
		r.read(1)! // fixed_frame_rate_flag
	}
	if r.read(1)! != 0 || r.read(1)! != 0 {
		return error('unsupported AVC VUI HRD parameters')
	}
	r.read(1)! // pic_struct_present_flag
	if r.read(1)! == 0 {
		return AvcMotionPolicy{}
	}
	allow_edges := r.read(1)! != 0
	if r.ue()! > 16 || r.ue()! > 16 {
		return error('invalid AVC VUI restriction')
	}
	log_x := r.ue()!
	log_y := r.ue()!
	if log_x > 15 || log_y > 15 {
		return error('invalid AVC VUI motion vector limit')
	}
	reorder := r.ue()!
	buffer := r.ue()!
	if buffer > 16 || reorder > buffer || buffer < max_refs {
		return error('invalid AVC VUI buffering restriction')
	}
	return AvcMotionPolicy{
		allow_edges: allow_edges
		max_x:       1 << log_x
		max_y:       1 << log_y
		max_reorder: reorder
	}
}

fn avc_pps(nal []u8, sps Sps, high bool) !Pps {
	mut r := Bits{
		data: nal_rbsp(nal, 8)!
	}
	id := r.ue()!
	if id > 255 || r.ue()! != sps.id || (r.read(1)! == 1) != high {
		return error('unsupported AVC picture parameters or slice groups')
	}
	bottom_poc_present := r.read(1)! == 1
	if (bottom_poc_present && sps.poc_bits == 0) || r.ue()! != 0 {
		return error('unsupported AVC picture parameters or slice groups')
	}
	l0_default := r.ue()!
	l1_default := r.ue()!
	if l0_default > 31 || l1_default > 31 {
		return error('unsupported AVC reference defaults')
	}
	weighted_pred := r.read(1)! == 1
	weighted_bipred := r.read(2)!
	if weighted_bipred == 3 || (!high && (weighted_pred || weighted_bipred != 0)) {
		return error('unsupported AVC weighted prediction flags')
	}
	qp := r.se()!
	qs := r.se()!
	chroma_qp := r.se()!
	if qp < -26 || qp > 25 || qs < -26 || qs > 25 || chroma_qp < -12 || chroma_qp > 12 {
		return error('invalid AVC quantization parameters')
	}
	deblocking := r.read(1)! != 0
	constrained_intra := r.read(1)! == 1
	if r.read(1)! != 0 {
		return error('unsupported AVC redundant pictures')
	}
	mut transform8x8 := false
	if high {
		// The PPS extension is optional. Probe its absence using a copied cursor.
		mut tail := r
		tail.trailing_rbsp() or {
			transform8x8 = r.read(1)! == 1
			if r.read(1)! != 0 || r.se()! != chroma_qp {
				return error('unsupported High AVC picture scaling or second chroma offset')
			}
			r.trailing_rbsp()!
		}
	} else {
		r.trailing_rbsp()!
	}
	return Pps{
		id:                 id
		initial_qp:         26 + qp
		l0_default:         l0_default
		l1_default:         l1_default
		chroma_qp_offset:   chroma_qp
		deblocking_flag:    deblocking
		cabac:              high
		weighted_pred:      weighted_pred
		weighted_bipred:    weighted_bipred
		bottom_poc_present: bottom_poc_present
		transform8x8:       transform8x8
		constrained_intra:  constrained_intra
	}
}

fn avc_config(data []u8, allow_high bool) !(int, Sps, Pps) {
	if data.len > 65536 {
		return error('AVC configuration exceeds size limit')
	}
	mut r := Bytes{
		data: data
	}
	if r.read_u8()! != 1 {
		return error('unsupported AVC configuration version')
	}
	profile := r.read_u8()!
	if profile != 66 && (!allow_high || profile != 100) {
		return error('only AVC Baseline configuration is supported')
	}
	high := profile == 100
	compatibility := r.read_u8()!
	level := r.read_u8()!
	length := r.read_u8()!
	if length & 0xfc != 0xfc || (length & 3) == 2 || r.read_u8()! != 0xe1 {
		return error('unsupported AVC NAL length or SPS count')
	}
	sps_length := r.read_u16()!
	sps := avc_sps(r.take(int(sps_length))!, profile, compatibility, level)!
	if r.read_u8()! != 1 {
		return error('expected one AVC PPS')
	}
	pps_length := r.read_u16()!
	pps := avc_pps(r.take(int(pps_length))!, sps, high)!
	if high && (r.read_u8()! != 0xfd || r.read_u8()! != 0xf8 || r.read_u8()! != 0xf8
		|| r.read_u8()! != 0) {
		return error('unsupported High AVC configuration extension')
	}
	if r.pos != data.len {
		return error('unexpected AVC configuration data')
	}
	return int(length & 3) + 1, sps, pps
}

struct AvcSliceHeader {
	first_mb    u32
	idr_id      u32
	no_output   bool
	qp          int
	deblock     AvcDeblock
	deblock_idc u32
	long_term   bool
	poc         AvcPoc0Syntax
}

fn avc_slice_header(mut r Bits, sps Sps, pps Pps) !AvcSliceHeader {
	return avc_idr_slice_header(mut r, sps, pps, false)
}

fn avc_idr_slice_header(mut r Bits, sps Sps, pps Pps, following bool) !AvcSliceHeader {
	first_mb := r.ue()!
	slice_type := r.ue()!
	if (!following && first_mb != 0) || slice_type !in [u32(2), 7]
		|| r.ue()! != pps.id || r.read(sps.frame_bits)! != 0 {
		return error('unsupported AVC IDR slice header')
	}
	idr_id := r.ue()!
	if idr_id > 65535 {
		return error('unsupported AVC IDR slice header')
	}
	poc := avc_poc0_header(mut r, sps, pps)!
	no_output := r.read(1)! != 0
	long_term := r.read(1)! != 0
	qp := avc_slice_qp(mut r, pps)!
	deblock, deblock_idc := avc_deblock_slice_header(mut r, pps.deblocking_flag)!
	return AvcSliceHeader{
		first_mb:    first_mb
		idr_id:      idr_id
		no_output:   no_output
		qp:          qp
		deblock:     deblock
		deblock_idc: deblock_idc
		long_term:   long_term
		poc:         poc
	}
}

fn avc_slice_qp(mut r Bits, pps Pps) !int {
	qp := pps.initial_qp + r.se()!
	if qp < 0 || qp > 51 {
		return error('invalid AVC slice quantization parameter')
	}
	return qp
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
// containing one slice of I_PCM, I_16x16 or Intra_4x4 macroblocks.
pub fn decode_avc(track Track, sample Sample) !VideoFrame {
	check_sample(track, sample, .avc)!
	if !sample.sync || sample.data.len > max_avc_sample {
		return error('AVC sample is not a supported sync sample')
	}
	length_size, sps, pps := avc_config(track.config, false)!
	picture := avc_idr(avc_sample_nal(sample, length_size)!, sample, sps, pps, false)!
	return picture.frame
}

fn avc_idr(nal []u8, sample Sample, sps Sps, pps Pps, short_term_only bool) !AvcDecodedPicture {
	if !sample.sync {
		return error('AVC IDR needs a sync sample')
	}
	mut r := Bits{
		data: nal_rbsp(nal, 5)!
	}
	slice := avc_slice_header(mut r, sps, pps)!
	if short_term_only && slice.long_term {
		return error('AVC long-term reference pictures are unsupported')
	}
	poc := slice.poc.derive(sps.poc_bits, AvcPoc0{}, true)!
	mut qp := slice.qp
	blocks := sps.mb_width * sps.mb_height
	// A compressed macroblock needs at least 6 bits for its header and DC token.
	minimum_bits := if blocks <= max_avc_intra_macroblocks { 6 } else { 384 * 8 }
	if r.data.len * 8 - r.pos < blocks * minimum_bits {
		return error('truncated AVC picture or compressed picture exceeds macroblock limit')
	}
	mut y := avc_plane(sps.mb_width, sps.mb_height, 16)
	mut cb := avc_plane(sps.mb_width, sps.mb_height, 8)
	mut cr := avc_plane(sps.mb_width, sps.mb_height, 8)
	mut filter_qps := []u8{len: if slice.deblock.enabled { blocks } else { 0 }}
	mut modes := []u8{len: if blocks <= max_avc_intra_macroblocks { blocks * 16 } else { 0 }, init: avc_intra4_dc}
	for row in 0 .. sps.mb_height {
		for col in 0 .. sps.mb_width {
			mb_type := r.ue()!
			if mb_type == 25 {
				r.zero_align()!
				if r.data.len - r.pos / 8 < 384 {
					return error('truncated AVC I_PCM macroblock')
				}
				y.decode_pcm(mut r, col, row)
				cb.decode_pcm(mut r, col, row)
				cr.decode_pcm(mut r, col, row)
			} else if mb_type == 0 && blocks <= max_avc_intra_macroblocks {
				qp = avc_intra4(mut r, col, row, pps.chroma_qp_offset, qp, mut modes, mut
					y, mut cb, mut cr)!
			} else if mb_type > 0 && mb_type <= 24 && blocks <= max_avc_intra_macroblocks {
				qp = avc_intra16(mut r, mb_type, col, row, pps.chroma_qp_offset, qp, mut
					y, mut cb, mut cr)!
			} else {
				return error('unsupported AVC macroblock type or compressed picture size')
			}
			// An I_PCM macroblock leaves the running QP unchanged. Its own
			// luma QP for filtering is zero (already in filter_qps).
			if slice.deblock.enabled && mb_type != 25 {
				filter_qps[row * sps.mb_width + col] = u8(qp)
			}
		}
	}
	r.trailing_rbsp()!
	// Intra prediction uses the unfiltered reconstruction everywhere.
	if slice.deblock.enabled {
		picture := AvcDeblockPicture{
			width:  sps.mb_width
			height: sps.mb_height
			qps:    filter_qps
		}
		for_chroma := pps.chroma_qp_offset
		slice.deblock.plane(mut y, picture, 0)
		slice.deblock.plane(mut cb, picture, for_chroma)
		slice.deblock.plane(mut cr, picture, for_chroma)
	}
	return AvcDecodedPicture{
		frame: VideoFrame{
			width:     y.stride
			height:    sps.mb_height * 16
			y:         y.pixels
			cb:        cb.pixels
			cr:        cr.pixels
			pts:       sample.pts
			timescale: sample.timescale
		}
		poc:   poc
	}
}
