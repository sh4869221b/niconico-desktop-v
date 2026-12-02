module media

struct Bits {
	data []u8
mut:
	pos int
}

fn (mut r Bits) read(count int) !u32 {
	if count < 0 || count > 32 || count > r.data.len * 8 - r.pos {
		return error('truncated or invalid codec bit field')
	}
	mut value := u32(0)
	for _ in 0 .. count {
		value = (value << 1) | u32((r.data[r.pos / 8] >> (7 - r.pos % 8)) & 1)
		r.pos++
	}
	return value
}

fn (mut r Bits) ue() !u32 {
	mut zeros := 0
	for r.read(1)! == 0 {
		zeros++
		if zeros > 30 {
			return error('AVC Exp-Golomb value exceeds limit')
		}
	}
	return (u32(1) << zeros) - 1 + r.read(zeros)!
}

fn (mut r Bits) se() !int {
	code := r.ue()!
	return if code & 1 == 0 { -int(code / 2) } else { int((code + 1) / 2) }
}

fn (mut r Bits) zero_align() ! {
	padding := (8 - r.pos % 8) % 8
	if r.read(padding)! != 0 {
		return error('nonzero codec alignment padding')
	}
}

fn (mut r Bits) trailing_rbsp() ! {
	if r.read(1)! != 1 {
		return error('missing AVC RBSP stop bit')
	}
	r.zero_align()!
	if r.pos != r.data.len * 8 {
		return error('extra data after AVC RBSP')
	}
}
