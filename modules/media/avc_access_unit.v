module media

const max_avc_access_unit_nals = 32
const max_avc_sei_bytes = 64 * 1024
const max_avc_sei_messages = 64
const max_avc_sei_type = 65535

// first_mb_in_slice=0 and slice_type=1 or 6 fit in the first RBSP byte:
// ue(0) + ue(1) = 1010, and ue(0) + ue(6) = 100111.
fn avc_single_b_slice(nal []u8) bool {
	return nal.len >= 2 && nal[0] & 31 == 1 && (nal[1] & 0xf0 == 0xa0 || nal[1] & 0xfc == 0x9c)
}

struct AvcAccessUnit {
mut:
	first  []u8
	second []u8
}

fn avc_sample_nal(sample Sample, length_size int) ![]u8 {
	return avc_sample_slices(sample, length_size, false)!.first
}

// 7.4.1.2.3. AUD?, SEI*, admitted slice NALs, then filler*.
// Keep the original VCL byte ranges and validate the complete sample.
fn avc_sample_slices(sample Sample, length_size int, allow_two_idr bool) !AvcAccessUnit {
	if sample.data.len > max_avc_sample {
		return error('AVC sample exceeds size limit')
	}
	if length_size !in [1, 2, 4] {
		return error('invalid AVC NAL length field width')
	}
	mut r := Bytes{
		data: sample.data
	}
	mut access := AvcAccessUnit{}
	mut seen_filler := false
	mut aud_type := -1
	mut sei_bytes_left := max_avc_sei_bytes
	mut sei_messages_left := max_avc_sei_messages
	for index in 0 .. max_avc_access_unit_nals {
		if r.pos == r.data.len {
			break
		}
		prefix := r.take(length_size) or { return error('truncated AVC NAL length') }
		mut length := u32(0)
		for byte in prefix {
			length = (length << 8) | u32(byte)
		}
		if length < 2 || length > u32(r.data.len - r.pos) {
			return error('invalid or truncated AVC NAL length')
		}
		nal := r.take(int(length))!
		if nal[0] & 0x80 != 0 {
			return error('invalid AVC forbidden_zero_bit')
		}
		nal_type := nal[0] & 31
		if access.first.len != 0 && nal_type != 12 && !(allow_two_idr && access.second.len == 0
			&& !seen_filler && nal_type == 5 && access.first[0] & 31 == 5) {
			return error('AVC access unit allows only filler after its single slice NAL')
		}
		match nal_type {
			1, 5 {
				// Table 7-5. The delimiter declares the allowed slice types.
				is_b := nal[0] == 0x01 || avc_single_b_slice(nal)
				if (nal_type == 5 && aud_type in [3, 4])
					|| (is_b && aud_type >= 0 && aud_type !in [2, 7])
					|| (nal_type == 1 && !is_b && aud_type in [0, 3, 4, 5]) {
					return error('AVC access unit delimiter excludes the picture type')
				}
				if access.first.len == 0 {
					access.first = nal
				} else {
					access.second = nal
				}
			}
			12 {
				if access.first.len == 0 {
					return error('AVC filler must follow its slice NAL')
				}
				// 7.3.2.7: zero or more ff_byte values and byte-aligned RBSP trailing bits.
				if nal[0] != 0x0c || nal.last() != 0x80 || nal[1..nal.len - 1].any(it != 0xff) {
					return error('invalid AVC filler NAL')
				}
				seen_filler = true
			}
			6 {
				if nal[0] != 0x06 {
					return error('invalid AVC SEI NAL header')
				}
				if nal.len - 1 > sei_bytes_left {
					return error('AVC access unit exceeds the SEI byte budget')
				}
				sei_bytes_left -= nal.len - 1
				sei_messages_left -= avc_sei_check(nal[1..], sei_messages_left)!
			}
			9 {
				if index != 0 {
					return error('AVC access unit delimiter must be first')
				}
				// primary_pic_type (3 bits), rbsp_stop_one_bit and four zeroes.
				if nal[0] != 0x09 || nal.len != 2 || nal[1] & 31 != 0x10 {
					return error('invalid AVC access unit delimiter')
				}
				aud_type = int(nal[1] >> 5)
			}
			else {
				return error('unsupported AVC access unit NAL type')
			}
		}
	}
	if r.pos != r.data.len {
		return error('AVC access unit exceeds the NAL count limit')
	}
	if access.first.len == 0 {
		return error('AVC access unit is missing its slice NAL')
	}
	return access
}

// 7.3.2.3 and D.1.7. Unregistered user data is opaque after the UUID.
// Keep rbsp_trailing_bits outside the byte reader for the messages.
fn avc_sei_check(ebsp []u8, messages_left int) !int {
	rbsp := avc_unescape_rbsp(ebsp, false)!
	if rbsp.len < 2 || rbsp.last() != 0x80 {
		return error('invalid AVC SEI RBSP trailing bits or empty SEI')
	}
	mut messages := 0
	mut r := Bytes{
		data: rbsp[..rbsp.len - 1]
	}
	for r.pos < r.data.len {
		if messages == messages_left {
			return error('AVC access unit exceeds the SEI message budget')
		}
		payload_type := avc_sei_extended(mut r, max_avc_sei_type)!
		payload_size := avc_sei_extended(mut r, max_avc_sei_bytes)!
		if payload_size > r.data.len - r.pos {
			return error('truncated AVC SEI payload')
		}
		if payload_type != 5 {
			return error('unsupported AVC SEI payload type ${payload_type}')
		}
		if payload_size < 16 {
			return error('truncated AVC SEI unregistered user-data UUID')
		}
		r.pos += payload_size
		messages++
	}
	return messages
}

fn avc_sei_extended(mut r Bytes, limit int) !int {
	mut value := 0
	for {
		byte := int(r.read_u8() or { return error('truncated AVC SEI type or size') })
		if byte > limit - value {
			return error('AVC SEI type or size exceeds the supported limit')
		}
		value += byte
		if byte != 255 {
			return value
		}
	}
	return value
}
