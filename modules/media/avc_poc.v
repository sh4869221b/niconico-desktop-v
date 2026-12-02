module media

struct AvcPoc0Syntax {
	lsb          u32
	bottom_delta int
}

struct AvcPoc0 {
	lsb    u32
	msb    int
	top    int
	bottom int
}

// 7.3.3: frame-only SPS, PicOrderCntType 0. Type 2 has no POC fields here.
fn avc_poc0_header(mut r Bits, sps Sps, pps Pps) !AvcPoc0Syntax {
	if sps.poc_bits == 0 {
		return AvcPoc0Syntax{}
	}
	lsb := r.read(sps.poc_bits)!
	delta := if pps.bottom_poc_present { r.se()! } else { 0 }
	return AvcPoc0Syntax{lsb, delta}
}

// 8.2.1.1 (8-3)–(8-5). The previous picture here is a reference, even for B.
fn (syntax AvcPoc0Syntax) derive_fields(bits int, prev AvcPoc0) !AvcPoc0 {
	modulus := i64(u32(1) << bits)
	diff := i64(syntax.lsb) - i64(prev.lsb)
	mut msb := i64(prev.msb)
	if diff <= -(modulus / 2) {
		msb += modulus
	} else if diff > modulus / 2 {
		msb -= modulus
	}
	top := msb + i64(syntax.lsb)
	bottom := top + i64(syntax.bottom_delta)
	for value in [msb, top, bottom]! {
		if value < -2147483648 || value > 2147483647 {
			return error('AVC picture order count exceeds signed 32-bit range')
		}
	}
	return AvcPoc0{syntax.lsb, int(msb), int(top), int(bottom)}
}

fn (poc AvcPoc0) first_field() int {
	return if poc.top < poc.bottom { poc.top } else { poc.bottom }
}

fn (poc AvcPoc0) last_field() int {
	return if poc.top > poc.bottom { poc.top } else { poc.bottom }
}

// The retained I/P anchors remain strictly ordered within an IDR interval.
fn (syntax AvcPoc0Syntax) derive(bits int, previous AvcPoc0, idr bool) !AvcPoc0 {
	if bits == 0 {
		return AvcPoc0{}
	}
	current := syntax.derive_fields(bits, if idr { AvcPoc0{} } else { previous })!
	first := current.first_field()
	if idr {
		if first != 0 {
			return error('invalid AVC IDR picture order count')
		}
	} else if first <= previous.last_field() {
		return error('AVC P picture order is not strictly increasing')
	}
	return current
}
