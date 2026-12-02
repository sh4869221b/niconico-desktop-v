module media

fn (mut a AvcCabac) end_single_macroblock() ! {
	if a.terminate()! != 1 {
		return error('High AVC CABAC must end after one macroblock')
	}
	a.finish_slice()!
}

fn avc_cabac_frame(sample Sample, y []u8, cb []u8, cr []u8) VideoFrame {
	return VideoFrame{
		width:     16
		height:    16
		y:         y
		cb:        cb
		cr:        cr
		pts:       sample.pts
		timescale: sample.timescale
	}
}

fn (mut plane AvcPlane) add_chroma_dc_blocks(coeffs AvcCoefficients, qp int) ! {
	if coeffs.count == 0 {
		return
	}
	dc := avc_chroma_dc(coeffs.values, qp)!
	for pos in 0 .. 4 {
		plane.add_residual_block(pos % 2, pos / 2, [16]int{}, dc[pos], qp)!
	}
}

fn avc_cabac_idr(nal []u8, sample Sample, sps Sps, pps Pps) !VideoFrame {
	if !sample.sync {
		return error('AVC IDR needs a sync sample')
	}
	mut header := avc_cabac_vcl_reader(nal)!
	slice := avc_slice_header(mut header, sps, pps)!
	if slice.long_term || slice.deblock.enabled {
		return error('High AVC CABAC IDR needs a short-term reference and disabled deblocking')
	}
	mut a := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, 1)!)!
	mut models := avc_cabac_i_models(slice.qp)
	// Table 9-36. An initial zero signals I_NxN. For an initial one the
	// next bin is coded with terminate: one selects I_PCM, zero selects I16.
	if models.bin(mut a, 3)! == 0 {
		return error('High AVC CABAC IDR requires I16 or I_PCM')
	}
	if a.terminate()! == 0 {
		mb := avc_cabac_i16_macroblock(mut a, mut models)!
		a.end_single_macroblock()!
		return avc_cabac_i16_frame(sample, slice.qp, pps.chroma_qp_offset, mb)
	}
	return avc_cabac_pcm(sample, a)
}

fn avc_cabac_pcm(sample Sample, a AvcCabac) !VideoFrame {
	mut pcm := a.bits
	pcm.zero_align()!
	if pcm.data.len - pcm.pos / 8 < 384 {
		return error('truncated AVC I_PCM macroblock')
	}
	mut y := avc_plane(1, 1, 16)
	mut cb := avc_plane(1, 1, 8)
	mut cr := avc_plane(1, 1, 8)
	y.decode_pcm(mut pcm, 0, 0)
	cb.decode_pcm(mut pcm, 0, 0)
	cr.decode_pcm(mut pcm, 0, 0)
	// Section 9.3.1.2: restart the engine without resetting the bin budget.
	// Only the slice-end bin follows this sole PCM macroblock.
	mut restarted := avc_cabac_start(pcm, a.bins_left)!
	restarted.end_single_macroblock()!
	return avc_cabac_frame(sample, y.pixels, cb.pixels, cr.pixels)
}

fn avc_cabac_p_picture(nal []u8, sample Sample, sps Sps, pps Pps, reference AvcReference) !VideoFrame {
	if nal[0] & 0x60 == 0 {
		return error('High AVC CABAC requires a reference P picture')
	}
	mut header := avc_cabac_vcl_reader(nal)!
	qp, deblock := avc_p_header(mut header, sps, pps, reference.next_frame)!
	if deblock.enabled {
		return error('High AVC CABAC P requires disabled deblocking')
	}
	mut a := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, 1)!)!
	mb := avc_cabac_p_macroblock(mut a, qp, pps.transform8x8)!
	a.end_single_macroblock()!
	previous := reference.frame
	if previous.width != 16 || previous.height != 16 || previous.y.len != 256
		|| previous.cb.len != 64 || previous.cr.len != 64 {
		return error('invalid stored AVC reference plane geometry')
	}
	mut y := avc_plane(1, 1, 16)
	mut cb := avc_plane(1, 1, 8)
	mut cr := avc_plane(1, 1, 8)
	avc_predict_partition(previous, avc_p_partition(0, 1, 0, 0), mb.motion, sps.motion, mut
		y.pixels, mut cb.pixels, mut cr.pixels)!
	for pos, block in mb.luma_blocks {
		if block.count != 0 {
			dc := avc_scale4(block.values[0], qp, 0)!
			y.add_residual_block(pos % 4, pos / 4, block.values, dc, qp)!
		}
	}
	chroma_qp := avc_chroma_qp(qp, pps.chroma_qp_offset)
	cb.add_chroma_dc_blocks(mb.chroma_dc.cb, chroma_qp)!
	cr.add_chroma_dc_blocks(mb.chroma_dc.cr, chroma_qp)!
	return avc_cabac_frame(sample, y.pixels, cb.pixels, cr.pixels)
}
