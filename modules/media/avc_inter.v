module media

// AvcDecoder decodes a single AVC track in decode order. Each successful access
// unit becomes the one short-term reference. Return frames have independent planes.
pub struct AvcDecoder {
	track       Track
	length_size int
	sps         Sps
	pps         Pps
mut:
	reference ?AvcReference
}

struct AvcReference {
	frame      VideoFrame
	next_frame u32
}

// new_avc_decoder opens the bounded Baseline I/P subset with one short-term
// reference and POC type 2. Create a new decoder when the init segment changes.
pub fn new_avc_decoder(track Track) !AvcDecoder {
	if track.codec != .avc || track.id == 0 || track.timescale == 0 {
		return error('invalid AVC track')
	}
	length_size, sps, pps := avc_config(track.config)!
	if sps.max_refs != 1 || sps.poc_bits != 0 || pps.l0_default != 0 {
		return error('AVC inter decoding needs POC type 2 and one active short-term reference')
	}
	if sps.mb_width * sps.mb_height > max_avc_intra_macroblocks {
		return error('AVC sequence picture exceeds macroblock limit')
	}
	return AvcDecoder{
		track:       Track{
			id:        track.id
			timescale: track.timescale
			codec:     .avc
		}
		length_size: length_size
		sps:         Sps{
			...sps
			motion: avc_inter_motion_policy(sps)!
		}
		pps:         pps
	}
}

// decode reads one IDR or reference P picture. On an error the current
// reference is preserved, so a corrected sample or a new IDR can be retried.
pub fn (mut decoder AvcDecoder) decode(sample Sample) !VideoFrame {
	check_sample(decoder.track, sample, .avc)!
	nal := avc_sample_nal(sample, decoder.length_size)!
	mut number := u32(0)
	frame := match nal[0] & 0x1f {
		5 {
			avc_idr(nal, sample, decoder.sps, decoder.pps, true)!
		}
		1 {
			reference := decoder.reference or {
				return error('AVC P picture needs a decoded reference')
			}

			number = reference.next_frame
			avc_p_picture(nal, sample, decoder.sps, decoder.pps, reference)!
		}
		else {
			return error('unsupported AVC picture NAL type')
		}
	}
	// Commit only after the complete picture and trailing bits have been checked.
	decoder.reference = AvcReference{
		frame:      VideoFrame{
			...frame
			y:  frame.y.clone()
			cb: frame.cb.clone()
			cr: frame.cr.clone()
		}
		next_frame: (number + 1) % (u32(1) << decoder.sps.frame_bits)
	}
	return frame
}

// 7.3.4, 7.3.4.1 and 7.3.4.3. POC type 2 has no extra POC fields.
fn avc_p_header(mut r Bits, sps Sps, pps Pps, next_frame u32) !(int, AvcDeblock) {
	first_mb := r.ue()!
	slice_type := r.ue()!
	if first_mb != 0 || slice_type !in [u32(0), 5] || r.ue()! != pps.id {
		return error('unsupported AVC P slice header')
	}
	if r.read(sps.frame_bits)! != next_frame {
		return error('AVC P frame_num does not follow its reference')
	}
	if r.read(1)! != 0 && r.ue()! != 0 {
		return error('AVC P slice must use one active reference')
	}
	if r.read(1)! != 0 {
		return error('AVC reference list modifications are unsupported')
	}
	if r.read(1)! != 0 {
		return error('AVC adaptive reference marking is unsupported')
	}
	qp := avc_slice_qp(mut r, pps)!
	deblock := avc_deblock_header(mut r, pps.deblocking_flag)!
	return qp, deblock
}

struct AvcMotion {
	x int
	y int
}

fn avc_median(a int, b int, c int) int {
	lo := if a < b { a } else { b }
	hi := if a > b { a } else { b }
	return if c < lo {
		lo
	} else if c > hi {
		hi
	} else {
		c
	}
}

// 8.4.1.1 and 8.4.1.3. All available neighbors have the same refIdx=0.
// A is left, B is above and C is upper right, falling back to upper left.
fn avc_motion_predict(vectors []AvcMotion, index int, width int, skipped bool) AvcMotion {
	x := index % width
	has_a := x > 0
	has_b := index >= width
	a := if has_a { vectors[index - 1] } else { AvcMotion{} }
	b := if has_b { vectors[index - width] } else { AvcMotion{} }
	if skipped && (!has_a || !has_b || a == AvcMotion{} || b == AvcMotion{}) {
		return AvcMotion{}
	}
	if !has_b {
		// If A is alone its vector is used. If none exist it is zero.
		return a
	}
	has_c := x + 1 < width || has_a
	if !has_a && !has_c {
		return b
	}
	c := if x + 1 < width { vectors[index - width + 1] } else { vectors[index - width - 1] }
	return AvcMotion{
		x: avc_median(a.x, b.x, c.x)
		y: avc_median(a.y, b.y, c.y)
	}
}

fn avc_motion_explicit(mut r Bits, predictor AvcMotion) !AvcMotion {
	// With one active list-0 reference, ref_idx_l0 is inferred as zero.
	dx := r.se()!
	dy := r.se()!
	if dx < -32768 || dx > 32767 || dy < -32768 || dy > 32767 {
		return error('AVC motion vector difference is outside the supported range')
	}
	return AvcMotion{
		x: predictor.x + dx
		y: predictor.y + dy
	}
}

fn avc_copy_block(mut dst []u8, src []u8, dst_x int, dst_y int, src_x int, src_y int,
	stride int, edge int) {
	for row in 0 .. edge {
		d := (dst_y + row) * stride + dst_x
		s := (src_y + row) * stride + src_x
		for col in 0 .. edge {
			dst[d + col] = src[s + col]
		}
	}
}

fn avc_predict_block(reference VideoFrame, index int, motion AvcMotion, policy AvcMotionPolicy,
	mut y []u8, mut cb []u8, mut cr []u8) ! {
	if motion.x < -policy.max_x || motion.x >= policy.max_x || motion.y < -policy.max_y
		|| motion.y >= policy.max_y {
		return error('AVC motion vector exceeds level or VUI limits')
	}
	mb_width := reference.width / 16
	dx := (index % mb_width) * 16
	dy := (index / mb_width) * 16
	width := reference.width / 2
	height := reference.height / 2
	luma := AvcReferencePlane{
		samples: reference.y
		width:   reference.width
		height:  reference.height
	}
	blue := AvcReferencePlane{
		samples: reference.cb
		width:   width
		height:  height
	}
	red := AvcReferencePlane{
		samples: reference.cr
		width:   width
		height:  height
	}
	avc_predict_plane(luma, dx, dy, motion, 16, false, policy.allow_edges, mut y)!
	avc_predict_plane(blue, dx / 2, dy / 2, motion, 8, true, policy.allow_edges, mut cb)!
	avc_predict_plane(red, dx / 2, dy / 2, motion, 8, true, policy.allow_edges, mut cr)!
}

fn avc_p_picture(nal []u8, sample Sample, sps Sps, pps Pps, reference AvcReference) !VideoFrame {
	// nal_rbsp also requires a nonzero nal_ref_idc (a reference picture).
	mut r := Bits{
		data: nal_rbsp(nal, 1)!
	}
	slice_qp, deblock := avc_p_header(mut r, sps, pps, reference.next_frame)!
	mut qp := slice_qp
	width := sps.mb_width * 16
	height := sps.mb_height * 16
	previous := reference.frame
	if previous.width != width || previous.height != height || previous.y.len != width * height
		|| previous.cb.len != width * height / 4 || previous.cr.len != width * height / 4 {
		return error('invalid stored AVC reference plane geometry')
	}
	mut y := avc_plane(sps.mb_width, sps.mb_height, 16)
	mut cb := avc_plane(sps.mb_width, sps.mb_height, 8)
	mut cr := avc_plane(sps.mb_width, sps.mb_height, 8)
	blocks := sps.mb_width * sps.mb_height
	mut vectors := []AvcMotion{len: blocks}
	mut filter_qps := []u8{len: if deblock.enabled { blocks } else { 0 }}
	mut pos := 0
	for pos < blocks {
		skip := r.ue()!
		if skip > u32(blocks - pos) {
			return error('AVC P skip run exceeds picture')
		}
		for _ in 0 .. int(skip) {
			motion := avc_motion_predict(vectors, pos, sps.mb_width, true)
			avc_predict_block(previous, pos, motion, sps.motion, mut y.pixels, mut cb.pixels, mut
				cr.pixels)!
			vectors[pos] = motion
			if deblock.enabled {
				filter_qps[pos] = u8(qp)
			}
			pos++
		}
		if pos == blocks {
			break
		}
		if r.ue()! != 0 {
			return error('only AVC P_Skip and P_L0_16x16 macroblocks are supported')
		}
		predictor := avc_motion_predict(vectors, pos, sps.mb_width, false)
		motion := avc_motion_explicit(mut r, predictor)!
		avc_predict_block(previous, pos, motion, sps.motion, mut y.pixels, mut cb.pixels, mut
			cr.pixels)!
		qp = avc_inter_residual(mut r, pos % sps.mb_width, pos / sps.mb_width, qp, pps.chroma_qp_offset, mut
			y, mut cb, mut cr)!
		vectors[pos] = motion
		if deblock.enabled {
			filter_qps[pos] = u8(qp)
		}
		pos++
	}
	r.trailing_rbsp()!
	// Return the filtered reconstruction for both output and the next reference.
	if deblock.enabled {
		picture := AvcDeblockPicture{
			width:       sps.mb_width
			height:      sps.mb_height
			qps:         filter_qps
			luma_counts: y.counts
			vectors:     vectors
		}
		deblock.plane(mut y, picture, 0)
		deblock.plane(mut cb, picture, pps.chroma_qp_offset)
		deblock.plane(mut cr, picture, pps.chroma_qp_offset)
	}
	return VideoFrame{
		width:     width
		height:    height
		y:         y.pixels
		cb:        cb.pixels
		cr:        cr.pixels
		pts:       sample.pts
		timescale: sample.timescale
	}
}
