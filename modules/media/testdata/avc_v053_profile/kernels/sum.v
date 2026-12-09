module kernels

// Read a slice and then a fixed lookup table with the normal bounds checks.
pub fn total(samples []u8, lookup [52]u8, phase int, rounds int) u64 {
	mut sum := u64(0)
	for i in 0 .. rounds {
		index := ((i & 4095) * 17 + phase) & 4095
		sum += lookup[samples[index]]
	}
	return sum
}
