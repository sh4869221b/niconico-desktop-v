module media

// 7.4.2.10, bound with the maximum supported 8-bit 4:2:0 picture.
const avc_cabac_max_bins = (32 * max_avc_sample) / 3 + 96 * max_macroblocks

struct AvcCabacContext {
mut:
	state_idx int
	mps       int
}

// 9.3.1.1, Eq. 9-5. The arithmetic right shift rounds negative products down.
fn avc_cabac_context(m i8, n i8, slice_qp int) AvcCabacContext {
	// Translate the lower bound of Clip3(1,126,...) to zero for avc_clip.
	pre := avc_clip((int(m) * avc_clip(slice_qp, 51) >> 4) + int(n) - 1, 125) + 1
	return if pre <= 63 {
		AvcCabacContext{
			state_idx: 63 - pre
		}
	} else {
		AvcCabacContext{
			state_idx: pre - 64
			mps:       1
		}
	}
}

enum AvcCabacPaddingPolicy {
	strict
	x264_final_byte
	x264_b
}

struct AvcCabac {
mut:
	bits           Bits
	range          int
	offset         int
	bins_left      int
	bypass_credit  int
	terminated     bool
	padding_policy AvcCabacPaddingPolicy
}

// Read CABAC VCL NALs, including non-reference B and escaped trailing zero words.
fn avc_cabac_vcl_reader(nal []u8) !Bits {
	if nal.len < 2 || nal.len > max_avc_sample || nal[0] & 0x80 != 0 || nal.last() == 0 {
		return error('invalid AVC CABAC slice NAL')
	}
	nal_type := nal[0] & 31
	if nal_type !in [u8(1), 5] || (nal_type == 5 && nal[0] & 0x60 == 0) {
		return error('unsupported AVC CABAC slice NAL type')
	}
	return Bits{
		data: avc_unescape_rbsp(nal[1..], true)!
	}
}

// For a complete single-slice, 8-bit 4:2:0 picture, RawMbBits / 32 == 96.
// A multi-slice decoder must instead share a picture budget across slices.
fn avc_cabac_single_slice_budget(nal_bytes int, picture_mbs int) !int {
	if nal_bytes < 2 || nal_bytes > max_avc_sample || picture_mbs < 1
		|| picture_mbs > max_macroblocks {
		return error('invalid AVC CABAC bin budget inputs')
	}
	return (32 * nal_bytes) / 3 + 96 * picture_mbs
}

// Dense IDRs may exceed the conformance formula when the encoder omits
// zero words. This opt-in work limit grants at most one extra decision per
// physical NAL bit and per raw 8-bit luma sample bit in the picture.
fn avc_cabac_idr_budget(nal_bytes int, picture_mbs int, allow_dense bool) !int {
	conforming := avc_cabac_single_slice_budget(nal_bytes, picture_mbs)!
	// A single-MB IDR can enter the I_PCM restart path.
	if !allow_dense || picture_mbs == 1 {
		return conforming
	}
	extra := avc_clip(8 * nal_bytes, 2048 * picture_mbs)
	return avc_clip(conforming + extra, avc_cabac_max_bins)
}

// 7.3.4 and 9.3.1.2. Start after the slice header, not at the start of a NAL.
// The input cursor is copied so a failed initialization cannot advance it.
fn avc_cabac_start(header Bits, bin_limit int) !AvcCabac {
	if header.data.len > max_avc_sample || header.pos < 0 || header.pos > header.data.len * 8
		|| bin_limit < 1 || bin_limit > avc_cabac_max_bins {
		return error('invalid AVC CABAC input or bin budget')
	}
	mut bits := header
	padding := (8 - bits.pos % 8) % 8
	if bits.read(padding)! != (u32(1) << padding) - 1 {
		return error('invalid AVC CABAC alignment bits')
	}
	offset := int(bits.read(9)!)
	if offset >= 510 {
		return error('invalid AVC CABAC initial offset')
	}
	return AvcCabac{
		bits:      bits
		range:     510
		offset:    offset
		bins_left: bin_limit
	}
}

fn (a AvcCabac) check_bin() ! {
	if a.terminated {
		return error('AVC CABAC engine is terminated')
	}
	if a.bins_left == 0 {
		return error('AVC CABAC bin budget exhausted')
	}
}

// A CABAC refill consumes one to seven bits, so it spans at most two bytes.
// avc_cabac_start validates the physical cursor before any decisions.
fn avc_cabac_refill(mut bits Bits, count int) !u32 {
	pos := bits.pos
	if count < 1 || count > 7 || count > bits.data.len * 8 - pos {
		return error('truncated or invalid codec bit field')
	}
	byte_index := pos / 8
	mut shift := 8 - pos % 8 - count
	mut window := u32(bits.data[byte_index])
	if shift < 0 {
		window = (window << 8) | u32(bits.data[byte_index + 1])
		shift += 8
	}
	bits.pos = pos + count
	return (window >> shift) & ((u32(1) << count) - 1)
}

// 9.3.3.2.2. At least 2, at most seven shifts. Read once so truncation
// leaves the caller's cursor unchanged, including a partial refill.
fn avc_cabac_renorm(mut bits Bits, interval int, offset int) !(int, int) {
	if interval < 2 || interval > 510 || offset < 0 || offset >= interval {
		return error('invalid AVC CABAC arithmetic state')
	}
	mut width := interval
	mut shift := 0
	for width < 256 {
		shift++
		width <<= 1
	}
	if shift == 0 {
		return width, offset
	}
	return width, int((u32(offset) << shift) | avc_cabac_refill(mut bits, shift)!)
}

// 9.3.3.2.1. Context state 63 is reserved for the equivalent termination
// process (ctxIdx 276). Use terminate() explicitly for that decision.
fn (mut a AvcCabac) regular(mut context AvcCabacContext) !int {
	a.check_bin()!
	state := context.state_idx
	mps := context.mps
	if state < 0 || state > 62 || mps !in [0, 1] {
		return error('invalid AVC CABAC probability state')
	}
	lps := int(avc_cabac_lps_range[state][(a.range >> 6) & 3])
	split := a.range - lps
	is_lps := a.offset >= split
	interval := if is_lps { lps } else { split }
	offset := if is_lps { a.offset - split } else { a.offset }
	width, normalized := avc_cabac_renorm(mut a.bits, interval, offset)!
	a.range = width
	a.offset = normalized
	a.bins_left--
	if is_lps {
		context.state_idx = int(avc_cabac_lps_next[state])
		if state == 0 {
			context.mps = 1 - mps
		}
		return 1 - mps
	}
	// Table 9-45 has a linear MPS transition through 61, then holds at 62.
	if state < 62 {
		context.state_idx++
	}
	return mps
}

// 9.3.3.2.3. No context or interval update.
fn (mut a AvcCabac) bypass() !int {
	a.check_bin()!
	offset := int((u32(a.offset) << 1) | avc_cabac_refill(mut a.bits, 1)!)
	// Debit only after reading the physical bit. Regular and termination
	// decisions always debit the original budget.
	if a.bypass_credit > 0 {
		a.bypass_credit--
	} else {
		a.bins_left--
	}
	if offset >= a.range {
		a.offset = offset - a.range
		return 1
	}
	a.offset = offset
	return 0
}

// 9.3.3.2.4. A one terminates without another bit read. The existing input
// bit (not the possibly decreased offset's LSB) is the last bit inserted.
fn (mut a AvcCabac) terminate() !int {
	a.check_bin()!
	interval := a.range - 2
	if a.offset >= interval {
		last := a.bits.pos - 1
		if (a.bits.data[last / 8] >> (7 - last % 8)) & 1 != 1 {
			return error('invalid AVC CABAC terminating bit')
		}
		a.range = interval
		a.bins_left--
		a.terminated = true
		return 1
	}
	width, offset := avc_cabac_renorm(mut a.bits, interval, a.offset)!
	a.range = width
	a.offset = offset
	a.bins_left--
	return 0
}

// 7.3.2.10. In a slice the bit already checked by terminate() is the
// rbsp_stop_one_bit. An I_PCM caller would instead parse PCM and restart.
fn (a AvcCabac) finish_slice() ! {
	if !a.terminated {
		return error('missing AVC CABAC slice termination')
	}
	mut bits := a.bits
	padding := (8 - bits.pos % 8) % 8
	alignment := bits.read(padding)!
	// x264 r3108 can set bit 0 of the final emitted byte. At least one
	// alignment bit must follow the verified stop, with no trailing words.
	allow_marker := padding > 0
		&& (a.padding_policy == .x264_final_byte || (a.padding_policy == .x264_b && padding == 6))
	if alignment != 0 && !(allow_marker && alignment == 1 && bits.pos == bits.data.len * 8) {
		return error('nonzero codec alignment padding')
	}
	trailing := bits.data[bits.pos / 8..]
	if trailing.len % 2 != 0 || trailing.any(it != 0) {
		return error('invalid AVC CABAC trailing zero words')
	}
}

enum AvcCabacInterSlice {
	p
	b
}

struct AvcCabacSkipContexts {
mut:
	models [3]AvcCabacContext
}

fn avc_cabac_skip_contexts(kind AvcCabacInterSlice, init_idc u32, slice_qp int) !AvcCabacSkipContexts {
	if init_idc > 2 {
		return error('invalid AVC cabac_init_idc')
	}
	row := match kind {
		.p { avc_cabac_p_skip_init[init_idc] }
		.b { avc_cabac_b_skip_init[init_idc] }
	}
	mut contexts := AvcCabacSkipContexts{}
	for i in 0 .. contexts.models.len {
		contexts.models[i] = avc_cabac_context(row[2 * i], row[2 * i + 1], slice_qp)
	}
	return contexts
}

// 9.3.3.1.1.1 for progressive pictures. A neighbour contributes zero
// when unavailable or skipped. The slice parser derives availability.
fn (mut skip AvcCabacSkipContexts) read(mut a AvcCabac, left_not_skipped bool, above_not_skipped bool) !bool {
	inc := int(left_not_skipped) + int(above_not_skipped)
	return a.regular(mut skip.models[inc])! == 1
}
