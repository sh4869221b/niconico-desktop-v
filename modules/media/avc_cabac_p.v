module media

struct AvcCabacModels {
mut:
	// State 63 lets regular() reject any decision with an uninitialized row.
	contexts [436]AvcCabacContext = [436]AvcCabacContext{init: AvcCabacContext{
	state_idx: 63
}}
}

fn avc_cabac_p_models(qp int) AvcCabacModels {
	mut models := AvcCabacModels{}
	for pair in avc_cabac_p_params {
		models.contexts[pair[0]] = avc_cabac_context(i8(pair[1]), i8(pair[2]), qp)
	}
	return models
}

fn (mut models AvcCabacModels) bin(mut a AvcCabac, index int) !int {
	return a.regular(mut models.contexts[index])
}

// 9.3.2.7 and 9.3.3.1.1.5. The first bin depends on the previous MB in
// decoding order, including at row boundaries. An absent delta is inferred zero.
fn (mut models AvcCabacModels) qp_delta(mut a AvcCabac, previous_delta int) !int {
	for mapped in 0 .. 53 {
		index := if mapped == 0 { 60 + int(previous_delta != 0) } else { 62 + int(mapped > 1) }
		if models.bin(mut a, index)! != 0 {
			continue
		}
		if mapped == 51 { // +26 is invalid, while 52 maps to -26.
			break
		}
		return if mapped & 1 == 0 { -(mapped / 2) } else { (mapped + 1) / 2 }
	}
	return error('invalid AVC macroblock QP delta')
}

// 9.3.2.3. The escape is unsigned and uses bypass bins. Its known ceiling
// bounds both the prefix loop and subsequent binary part.
fn avc_cabac_exp_suffix(mut a AvcCabac, order int, limit int) !int {
	mut prefix := 0
	for k in order .. 16 {
		if a.bypass()! == 0 {
			mut suffix := 0
			for _ in 0 .. k {
				suffix = suffix * 2 + a.bypass()!
			}
			if suffix <= limit - prefix {
				return prefix + suffix
			}
			break
		}
		prefix += 1 << k
		if prefix > limit {
			break
		}
	}
	return error('AVC CABAC Exp-Golomb suffix exceeds bound')
}

fn avc_cabac_signed_magnitude(mut a AvcCabac, magnitude int) !int {
	if magnitude == 0 {
		return 0
	}
	if a.bypass()! == 1 {
		return -magnitude
	}
	if magnitude == 32768 {
		return error('positive AVC CABAC signed value exceeds bound')
	}
	return magnitude
}

// Table 9-39 and 9.3.3.1.1.7. Use syntax differences from the neighbours,
// independently of the vectors reconstructed for motion compensation.
fn (mut models AvcCabacModels) mvd(mut a AvcCabac, base int, neighbor_abs int) !int {
	first_inc := int(neighbor_abs > 2) + int(neighbor_abs > 32)
	for magnitude in 0 .. 9 {
		inc := if magnitude == 0 { first_inc } else { avc_clip(magnitude + 2, 6) }
		if models.bin(mut a, base + inc)! == 0 {
			return avc_cabac_signed_magnitude(mut a, magnitude)
		}
	}
	escape := avc_cabac_exp_suffix(mut a, 3, 32768 - 9)!
	return avc_cabac_signed_magnitude(mut a, 9 + escape)
}

struct AvcCabacPattern {
	present bool
	luma    int
	chroma  int
}

// 9.3.3.1.1.4. A present but uncoded luma neighbour contributes one here.
fn (mut models AvcCabacModels) patterns(mut a AvcCabac, left AvcCabacPattern,
	above AvcCabacPattern) !(int, int) {
	mut pattern := 0
	for i in 0 .. 4 {
		left_uncoded := if i % 2 != 0 {
			pattern & (1 << (i - 1)) == 0
		} else {
			left.present && left.luma & (1 << (i + 1)) == 0
		}
		above_uncoded := if i >= 2 {
			pattern & (1 << (i - 2)) == 0
		} else {
			above.present && above.luma & (1 << (i + 2)) == 0
		}
		inc := int(left_uncoded) + 2 * int(above_uncoded)
		if models.bin(mut a, 73 + inc)! == 1 {
			pattern |= 1 << i
		}
	}
	chroma_nonzero := int(left.chroma != 0) + 2 * int(above.chroma != 0)
	chroma_ac := int(left.chroma == 2) + 2 * int(above.chroma == 2)
	chroma := if models.bin(mut a, 77 + chroma_nonzero)! == 1 {
		1 + models.bin(mut a, 81 + chroma_ac)!
	} else {
		0
	}
	return pattern, chroma
}

struct AvcCabacResidualLayout {
	count        int
	significant  int
	last         int
	level        int
	gt_one_limit int
}

// Tables 9-40 and 9-42, block categories 0 through 4 for progressive 4:2:0.
const avc_cabac_i16_dc_layout = AvcCabacResidualLayout{16, 105, 166, 227, 4}
const avc_cabac_i16_ac_layout = AvcCabacResidualLayout{15, 120, 181, 237, 4}
const avc_cabac_luma4_layout = AvcCabacResidualLayout{16, 134, 195, 247, 4}
const avc_cabac_chroma_dc_layout = AvcCabacResidualLayout{4, 149, 210, 257, 3}
const avc_cabac_chroma_ac_layout = AvcCabacResidualLayout{15, 152, 213, 266, 4}

// Tables 9-34 and 9-40, equations 9-23/24.
fn (mut models AvcCabacModels) level(mut a AvcCabac, layout AvcCabacResidualLayout,
	eq_one int, gt_one int) !int {
	first_inc := if gt_one == 0 { avc_clip(eq_one + 1, 4) } else { 0 }
	next := layout.level + 5 + avc_clip(gt_one, layout.gt_one_limit)
	for minus_one in 0 .. 14 {
		index := if minus_one == 0 { layout.level + first_inc } else { next }
		if models.bin(mut a, index)! == 0 {
			return avc_cabac_signed_magnitude(mut a, minus_one + 1)
		}
	}
	escape := avc_cabac_exp_suffix(mut a, 0, 32768 - 15)!
	return avc_cabac_signed_magnitude(mut a, 15 + escape)
}

fn (mut models AvcCabacModels) residual(mut a AvcCabac, layout AvcCabacResidualLayout) !AvcCoefficients {
	mut scans := [16]int{}
	mut count := 0
	mut last_found := false
	for scan in 0 .. layout.count - 1 {
		if models.bin(mut a, layout.significant + scan)! == 1 {
			scans[count] = scan
			count++
			if models.bin(mut a, layout.last + scan)! == 1 {
				last_found = true
				break
			}
		}
	}
	if !last_found {
		scans[count] = layout.count - 1
		count++
	}
	mut coeffs := [16]int{}
	mut eq_one := 0
	mut gt_one := 0
	for i := count - 1; i >= 0; i-- {
		level := models.level(mut a, layout, eq_one, gt_one)!
		pos := match layout.count {
			4 { scans[i] }
			15 { avc_zigzag4[scans[i] + 1] }
			else { avc_zigzag4[scans[i]] }
		}
		coeffs[pos] = level
		if level == 1 || level == -1 {
			eq_one++
		} else {
			gt_one++
		}
	}
	return AvcCoefficients{
		values: coeffs
		count:  u8(count)
	}
}

struct AvcCabacBlockEdges {
	left  int // Coded flags of the adjacent MB, in raster 4x4 order.
	above int
}

fn (e AvcCabacBlockEdges) inc(flags int, side int, x int, y int) int {
	pos := y * side + x
	left := if x == 0 { (e.left >> (pos + side - 1)) & 1 } else { (flags >> (pos - 1)) & 1 }
	above := if y == 0 {
		(e.above >> (pos + side * (side - 1))) & 1
	} else {
		(flags >> (pos - side)) & 1
	}
	return left + 2 * above
}

struct AvcCabacAcBlocks {
	coeffs [16]AvcCoefficients
	flags  int
}

fn (mut models AvcCabacModels) luma4_blocks(mut a AvcCabac, pattern int,
	edges AvcCabacBlockEdges) !AvcCabacAcBlocks {
	mut coeffs := [16]AvcCoefficients{}
	mut flags := 0
	mut nonzero := 0
	for index in 0 .. 16 {
		group := 1 << (index / 4)
		if pattern & group == 0 {
			continue
		}
		x, y := avc_block_position(index, 4)
		pos := y * 4 + x
		if models.bin(mut a, 93 + edges.inc(flags, 4, x, y))! != 0 {
			coeffs[pos] = models.residual(mut a, avc_cabac_luma4_layout)!
			flags |= 1 << pos
			nonzero |= group
		}
	}
	if nonzero != pattern {
		return error('High AVC CABAC luma pattern marks an empty group')
	}
	return AvcCabacAcBlocks{coeffs, flags}
}

// 9.3.3.1.1.9. Adjacent coefficient blocks may be in this MB or across
// its left/top edges. DC and AC flags are kept separately.
fn (mut models AvcCabacModels) ac_blocks(mut a AvcCabac, layout AvcCabacResidualLayout,
	cbf_base int, side int, edges AvcCabacBlockEdges) !AvcCabacAcBlocks {
	mut coeffs := [16]AvcCoefficients{}
	mut flags := 0
	for index in 0 .. side * side {
		x, y := avc_block_position(index, side)
		pos := y * side + x
		if models.bin(mut a, cbf_base + edges.inc(flags, side, x, y))! == 1 {
			coeffs[pos] = models.residual(mut a, layout)!
			flags |= 1 << pos
		}
	}
	return AvcCabacAcBlocks{
		coeffs: coeffs
		flags:  flags
	}
}

struct AvcCabacChromaEdges {
	cb_dc_inc int
	cr_dc_inc int
	cb_ac     AvcCabacBlockEdges
	cr_ac     AvcCabacBlockEdges
}

struct AvcCabacChroma {
	cb_dc AvcCoefficients
	cr_dc AvcCoefficients
	cb_ac AvcCabacAcBlocks
	cr_ac AvcCabacAcBlocks
}

// Cb DC then Cr DC, then all Cb AC and all Cr AC. Cb and Cr share the
// context probabilities, but have independent coded flags.
fn (mut models AvcCabacModels) chroma(mut a AvcCabac, pattern int,
	edges AvcCabacChromaEdges) !AvcCabacChroma {
	if pattern == 0 {
		return AvcCabacChroma{}
	}
	cb_dc := if models.bin(mut a, 97 + edges.cb_dc_inc)! == 1 {
		models.residual(mut a, avc_cabac_chroma_dc_layout)!
	} else {
		AvcCoefficients{}
	}
	cr_dc := if models.bin(mut a, 97 + edges.cr_dc_inc)! == 1 {
		models.residual(mut a, avc_cabac_chroma_dc_layout)!
	} else {
		AvcCoefficients{}
	}
	if pattern == 1 && cb_dc.count == 0 && cr_dc.count == 0 {
		return error('High AVC CABAC chroma pattern marks empty DC blocks')
	}
	mut cb_ac := AvcCabacAcBlocks{}
	mut cr_ac := AvcCabacAcBlocks{}
	if pattern == 2 {
		cb_ac = models.ac_blocks(mut a, avc_cabac_chroma_ac_layout, 101, 2, edges.cb_ac)!
		cr_ac = models.ac_blocks(mut a, avc_cabac_chroma_ac_layout, 101, 2, edges.cr_ac)!
		if cb_ac.flags == 0 && cr_ac.flags == 0 {
			return error('High AVC CABAC chroma pattern marks empty AC blocks')
		}
	}
	return AvcCabacChroma{
		cb_dc: cb_dc
		cr_dc: cr_dc
		cb_ac: cb_ac
		cr_ac: cr_ac
	}
}

struct AvcCabacPMacroblock {
	AvcCabacInterResidual
	intra_kind AvcCabacIntraKind
	mb_type    u32
	parts      [16]AvcCabacMotionPart
	part_count int
	skipped    bool
}

struct AvcCabacInterResidual {
	qp_delta       int
	pattern        int
	chroma_pattern int
	luma_flags     int
	luma_blocks    [16]AvcCoefficients // Raster positions, independent of CABAC scan order.
	luma8          [4][64]int
	transform8x8   bool
	chroma         AvcCabacChroma
}

struct AvcCabacMotionPart {
	geometry AvcPartition
	mvd      AvcMotion
	ref_idx  u8
}

struct AvcCabacPState {
	AvcCabacIState
	skipped bool
}

fn (mb AvcCabacPMacroblock) state() AvcCabacPState {
	return AvcCabacPState{
		AvcCabacIState: mb.AvcCabacInterResidual.state()
		skipped:        mb.skipped
	}
}

fn (res AvcCabacInterResidual) state() AvcCabacIState {
	return AvcCabacIState{
		pattern:      AvcCabacPattern{true, res.pattern, res.chroma_pattern}
		transform8x8: res.transform8x8
		luma_flags:   res.luma_flags
		cb_dc:        res.chroma.cb_dc.count != 0
		cr_dc:        res.chroma.cr_dc.count != 0
		cb_ac:        res.chroma.cb_ac.flags
		cr_ac:        res.chroma.cr_ac.flags
	}
}

struct AvcCabacPNeighbors {
	left  AvcCabacPState
	above AvcCabacPState
}

// Table 9-38. The four types are signalled before any of their MVDs.
fn (mut models AvcCabacModels) sub_mb_type(mut a AvcCabac) !int {
	if models.bin(mut a, 21)! != 0 {
		return 0 // 8x8
	}
	if models.bin(mut a, 22)! == 0 {
		return 1 // 8x4
	}
	return 3 - models.bin(mut a, 23)! // 4x8 (011), 4x4 (010)
}

fn (mut models AvcCabacModels) p_partitions(mut a AvcCabac, pos int, width int, mb_type u32) !([16]AvcPartition, int, bool) {
	mut geometry := [16]AvcPartition{}
	if mb_type != 3 {
		count := 1 + int(mb_type != 0)
		for index in 0 .. count {
			geometry[index] = avc_p_partition(pos, width, mb_type, index)
		}
		return geometry, count, true
	}
	mut count := 0
	mut all_8x8 := true
	for region in 0 .. 4 {
		subtype := models.sub_mb_type(mut a)!
		w := [8, 8, 4, 4]![subtype]
		h := [8, 4, 8, 4]![subtype]
		if subtype != 0 {
			all_8x8 = false
		}
		for index in 0 .. 64 / (w * h) {
			geometry[count] = avc_p_subpartition(pos, width, region, w, h, index)
			count++
		}
	}
	return geometry, count, all_8x8
}

// Table 9-34, 9.3.3.1.1.6. Every valid index consumes its unary terminator.
fn (mut models AvcCabacModels) ref_index(mut a AvcCabac, left u8, above u8, active_refs int) !u8 {
	mut context := 54 + int(left > 0) + 2 * int(above > 0)
	for index in 0 .. active_refs {
		if models.bin(mut a, context)! == 0 {
			return u8(index)
		}
		context = if index == 0 { 58 } else { 59 }
	}
	return error('High AVC CABAC reference index exceeds the active reference list')
}

fn avc_cabac_p_macroblock(mut a AvcCabac, mut models AvcCabacModels, transform8x8 bool,
	n AvcCabacPNeighbors, previous_delta int, pos int, mut deltas AvcMotionGrid, active_refs int) !AvcCabacPMacroblock {
	left_coded := n.left.pattern.present && !n.left.skipped
	above_coded := n.above.pattern.present && !n.above.skipped
	width := deltas.stride / 4
	mut parts := [16]AvcCabacMotionPart{}
	if models.bin(mut a, 11 + int(left_coded) + int(above_coded))! == 1 {
		parts[0] = AvcCabacMotionPart{
			geometry: avc_p_partition(pos, width, 0, 0)
		}
		return AvcCabacPMacroblock{
			parts:      parts
			part_count: 1
			skipped:    true
		}
	}
	// Tables 9-37 and 9-41: 000=16x16, 011=16x8, 010=8x16, 001=P_8x8.
	if models.bin(mut a, 14)! != 0 {
		if models.bin(mut a, 17)! == 0 {
			return AvcCabacPMacroblock{
				intra_kind: .nxn
			}
		}
		if a.terminate()! == 1 {
			return error('High AVC CABAC P I_PCM is unsupported')
		}
		return AvcCabacPMacroblock{
			intra_kind: .i16
		}
	}
	split := models.bin(mut a, 15)! != 0
	last_bin := models.bin(mut a, if split { 17 } else { 16 })!
	mb_type := if split { u32(2 - last_bin) } else { u32(3 * last_bin) }
	// Four regions with at most four partitions each cap the geometry at 16.
	geometry, count, transform_allowed := models.p_partitions(mut a, pos, width, mb_type)!
	if active_refs > 1 {
		// All parent reference indices precede every MVD. Each 8x8 parent
		// supplies the same index to all of its subpartitions.
		ref_groups := if mb_type == 3 { 4 } else { count }
		for index in 0 .. ref_groups {
			parent := if mb_type == 3 {
				avc_p_subpartition(pos, width, index, 8, 8, 0)
			} else {
				geometry[index]
			}
			x, y := parent.x / 4, parent.y / 4
			ref_idx := models.ref_index(mut a, deltas.at(x - 1, y).ref_idx, deltas.at(x,
				y - 1).ref_idx, active_refs)!
			deltas.store_cell(parent, AvcMotionCell{ ref_idx: ref_idx })
		}
	}
	for index in 0 .. count {
		part := geometry[index]
		x, y := part.x / 4, part.y / 4
		ref_idx := deltas.at(x, y).ref_idx
		left := deltas.at(x - 1, y).vector
		above := deltas.at(x, y - 1).vector
		mvd := AvcMotion{
			x: models.mvd(mut a, 40, avc_abs_diff(left.x, 0) + avc_abs_diff(above.x, 0))!
			y: models.mvd(mut a, 47, avc_abs_diff(left.y, 0) + avc_abs_diff(above.y, 0))!
		}
		// The first partition can supply the second partition's A or B.
		// Skipped and unavailable partitions remain zero in this syntax grid.
		deltas.store_cell(part, AvcMotionCell{ vector: mvd, ready: true, ref_idx: ref_idx })
		parts[index] = AvcCabacMotionPart{part, mvd, ref_idx}
	}
	residual := models.inter_residual(mut a, transform8x8 && transform_allowed, AvcCabacINeighbors{n.left.AvcCabacIState, n.above.AvcCabacIState},
		previous_delta)!
	return AvcCabacPMacroblock{
		AvcCabacInterResidual: residual
		mb_type:               mb_type
		parts:                 parts
		part_count:            count
	}
}

// 7.3.5 and 9.3.3.1. P and explicit B inter MBs share CBP, transform, QP and coefficient syntax.
fn (mut models AvcCabacModels) inter_residual(mut a AvcCabac, transform8x8_allowed bool,
	n AvcCabacINeighbors, previous_delta int) !AvcCabacInterResidual {
	pattern, chroma_pattern := models.patterns(mut a, n.left.pattern, n.above.pattern)!
	if pattern == 0 && chroma_pattern == 0 {
		return AvcCabacInterResidual{} // mb_qp_delta is inferred zero.
	}
	// 7.3.5 and Eq. 9-20. A smaller subpartition or zero luma pattern
	// omits the flag. Skipped and unavailable neighbours contribute zero.
	use_transform8x8 := pattern != 0 && transform8x8_allowed
		&& models.bin(mut a, 399 + int(n.left.transform8x8) + int(n.above.transform8x8))! == 1
	qp_delta := models.qp_delta(mut a, previous_delta)!
	mut blocks := AvcCabacAcBlocks{}
	mut luma8 := [4][64]int{}
	if use_transform8x8 {
		for index in 0 .. 4 {
			if pattern & (1 << index) != 0 {
				luma8[index] = models.residual8(mut a)!
			}
		}
	} else {
		blocks = models.luma4_blocks(mut a, pattern, AvcCabacBlockEdges{n.left.luma_flags, n.above.luma_flags})!
	}
	chroma := models.chroma(mut a, chroma_pattern, AvcCabacChromaEdges{
		cb_dc_inc: int(n.left.cb_dc) + 2 * int(n.above.cb_dc)
		cr_dc_inc: int(n.left.cr_dc) + 2 * int(n.above.cr_dc)
		cb_ac:     AvcCabacBlockEdges{
			left:  n.left.cb_ac
			above: n.above.cb_ac
		}
		cr_ac:     AvcCabacBlockEdges{
			left:  n.left.cr_ac
			above: n.above.cr_ac
		}
	})!
	return AvcCabacInterResidual{
		qp_delta:       qp_delta
		pattern:        pattern
		chroma_pattern: chroma_pattern
		luma_flags:     if use_transform8x8 { avc_luma8_flags(pattern) } else { blocks.flags }
		luma_blocks:    blocks.coeffs
		luma8:          luma8
		transform8x8:   use_transform8x8
		chroma:         chroma
	}
}
