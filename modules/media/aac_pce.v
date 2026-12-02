module media

struct AacProgram {
	tag       u32
	channels  int
	audio_tag u32
	data_tags u32
}

// ISO/IEC 14496-3 General Audio program_config_element().
fn aac_read_pce(mut r Bits, rate int) !AacProgram {
	tag := r.read(4)!
	if r.read(2)! != 1 {
		return error('unsupported AAC program configuration profile')
	}
	frequency := r.read(4)!
	if rate !in [44100, 48000] || frequency >= u32(aac_sample_rates.len)
		|| aac_sample_rates[frequency] != rate {
		return error('AAC program configuration sample rate does not match a supported rate')
	}
	front := r.read(4)!
	side := r.read(4)!
	back := r.read(4)!
	lfe := r.read(2)!
	data_count := int(r.read(3)!)
	coupling := r.read(4)!
	if front != 1 || side != 0 || back != 0 || lfe != 0 || coupling != 0 {
		return error('unsupported AAC program configuration layout')
	}
	if r.read(3)! != 0 { // mono, stereo and matrix mixdown presence flags
		return error('unsupported AAC program configuration mixdown')
	}
	channels := int(r.read(1)!) + 1
	audio_tag := r.read(4)!
	mut data_tags := u32(0)
	for _ in 0 .. data_count {
		mask := u32(1) << r.read(4)!
		if data_tags & mask != 0 {
			return error('duplicate associated AAC data tag')
		}
		data_tags |= mask
	}
	r.read((8 - r.pos % 8) % 8)! // byte_alignment()
	comment_bytes := int(r.read(8)!)
	aac_skip_bytes(mut r, comment_bytes)!
	return AacProgram{
		tag:       tag
		channels:  channels
		audio_tag: audio_tag
		data_tags: data_tags
	}
}

fn aac_read_dse(mut r Bits, declared u32) ! {
	mask := u32(1) << r.read(4)!
	if declared & mask == 0 {
		return error('undeclared AAC data stream element tag')
	}
	align := r.read(1)! != 0
	mut bytes := int(r.read(8)!)
	if bytes == 255 {
		bytes += int(r.read(8)!)
	}
	if align {
		r.read((8 - r.pos % 8) % 8)! // byte_alignment()
	}
	aac_skip_bytes(mut r, bytes)!
}

fn aac_skip_bytes(mut r Bits, count int) ! {
	bits := count * 8
	if bits > r.data.len * 8 - r.pos {
		return error('truncated AAC program comment or data stream')
	}
	r.pos += bits
}
