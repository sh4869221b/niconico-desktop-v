module media

struct AvcBSliceHeader {
	qp              int
	deblock         AvcDeblock
	poc             AvcPoc0
	spatial_direct  bool
	reference_slots [2]int
	second_l0       int = -1
	marking         AvcReferenceMarking
}

fn (slice AvcBSliceHeader) active_l0() int {
	return 1 + int(slice.second_l0 >= 0)
}

fn (slice AvcBSliceHeader) l0_slot(index u8) int {
	return if index == 0 { slice.reference_slots[0] } else { slice.second_l0 }
}

// 7.3.3 and 8.2.4.2.3. This subset uses disjoint default lists
// with one or two past L0 pictures and a single future L1 picture.
fn avc_cabac_b_header(mut r Bits, sps Sps, pps Pps, reference AvcReference,
	is_reference bool) !AvcBSliceHeader {
	if r.ue()! != 0 || r.ue()! !in [u32(1), 6] || r.ue()! != pps.id {
		if is_reference {
			return error('unsupported AVC reference B slice header')
		}
		return error('unsupported AVC non-reference slice header')
	}
	if sps.poc_bits == 0 {
		return error('High AVC B requires picture order count type 0')
	}
	// 7.4.2.1.1 and Annex E.2.1: Baseline and the High no-B
	// constraint forbid B. High set3 infers zero reorder when absent.
	if sps.compatibility & 0x84 != 0 {
		return error('AVC sequence profile constraints exclude B slices')
	}
	max_reorder := sps.motion.max_reorder or {
		if sps.compatibility & 0x10 != 0 { u32(0) } else { u32(16) }
	}

	if max_reorder == 0 {
		return error('AVC sequence VUI excludes picture reordering')
	}
	if !is_reference && !reference.latest_b && reference.count < 2 {
		return error('High AVC B picture requires exactly two decoded reference anchors')
	}
	if r.read(sps.frame_bits)! != reference.next_frame {
		return error('AVC B frame_num does not follow its reference anchors')
	}
	syntax := avc_poc0_header(mut r, sps, pps)!
	poc := syntax.derive_fields(sps.poc_bits, reference.pocs[0])!
	// Only the later leaf is supported. An earlier leaf could require two
	// pictures decoded ahead of it in output order instead of one.
	if !is_reference && reference.latest_b && poc.first_field() <= reference.pocs[0].last_field() {
		return error('High AVC dependent B must follow its reference B in picture order')
	}
	slots, past_count := avc_b_straddling_slots(reference, poc)!
	spatial_direct := r.read(1)! != 0
	mut l0 := pps.l0_default
	mut l1 := pps.l1_default
	if r.read(1)! != 0 {
		l0 = r.ue()!
		l1 = r.ue()!
	}
	if r.read(1)! != 0 || r.read(1)! != 0 {
		return error('AVC B reference list modifications are unsupported')
	}
	if pps.weighted_bipred == 1 {
		return error('High AVC B explicit prediction weights are unsupported')
	}
	marking := if is_reference {
		avc_reference_b_marking(mut r, reference, 1 << sps.frame_bits, int(sps.max_refs))!
	} else {
		AvcReferenceMarking{}
	}
	if l0 > 1 || l1 != 0 {
		return error('High AVC B supports at most two L0 references and one L1 reference')
	}
	if is_reference && reference.latest_b {
		return error('High AVC reference B does not support nested reference B pictures')
	}
	if l0 == 1 {
		// For a two-command reference B, the extra older picture is outside
		// the active lists and both removals still refer to the old DPB.
		full_with_pair := is_reference && marking.remove_slots[1] >= 0 && reference.count == 4
			&& past_count == 3
		if slots[2] < 0 || (reference.count != 3 && !full_with_pair) {
			return error('High AVC B with two L0 references requires two past pictures and one future picture')
		}
	} else if reference.count != 2 && !reference.latest_b {
		return error('High AVC B picture requires exactly two decoded reference anchors')
	}
	if r.ue()! != 0 {
		return error('High AVC CABAC B requires cabac_init_idc 0')
	}
	qp := avc_slice_qp(mut r, pps)!
	deblock := avc_deblock_header(mut r, pps.deblocking_flag)!
	return AvcBSliceHeader{
		qp:              qp
		deblock:         deblock
		poc:             poc
		spatial_direct:  spatial_direct
		reference_slots: [slots[0], slots[1]]!
		second_l0:       if l0 == 1 { slots[2] } else { -1 }
		marking:         marking
	}
}

// 8.2.4.2.3: the first default L0/L1 entries are the nearest past/future
// pictures. Requiring both sides makes the identical-list swap inapplicable.
fn avc_b_straddling_slots(reference AvcReference, poc AvcPoc0) !([3]int, int) {
	mut past := -1
	mut second := -1
	mut future := -1
	mut past_count := 0
	for slot in 0 .. reference.count {
		candidate := reference.pocs[slot]
		if candidate.last_field() < poc.first_field() {
			past_count++
			if past < 0 || candidate.first_field() > reference.pocs[past].first_field() {
				second = past
				past = slot
			} else if second < 0 || candidate.first_field() > reference.pocs[second].first_field() {
				second = slot
			}
		} else if candidate.first_field() > poc.last_field() {
			if future < 0 || candidate.first_field() < reference.pocs[future].first_field() {
				future = slot
			}
		} else {
			return error('AVC B picture order does not lie strictly between its anchors')
		}
	}
	if past < 0 || future < 0 {
		return error('AVC B picture order does not lie strictly between its anchors')
	}
	return [past, future, second]!, past_count
}

fn avc_cabac_b_models(qp int) AvcCabacModels {
	mut models := avc_cabac_p_models(qp)
	// Table 9-14, cabac_init_idc 0, ctxIdx 27–35 for B mb_type.
	for i, pair in [[26, 67]!, [16, 90]!, [9, 104]!, [-46, 127]!,
		[-20, 104]!, [1, 67]!, [-13, 78]!, [-11, 65]!, [1, 62]!]! {
		models.contexts[27 + i] = avc_cabac_context(i8(pair[0]), i8(pair[1]), qp)
	}
	// Table 9-14, cabac_init_idc 0, B sub_mb_type contexts.
	for i, pair in [[-6, 86]!, [-17, 95]!, [-6, 61]!, [9, 45]!]! {
		models.contexts[36 + i] = avc_cabac_context(i8(pair[0]), i8(pair[1]), qp)
	}
	return models
}

enum AvcCabacBMode {
	l0
	l1
	bi
	skip
	direct
	split
	sub8
	intra_nxn
	intra_i16
}

fn (mode AvcCabacBMode) uses(list int) bool {
	return mode == .bi || int(mode) == list
}

fn (mode AvcCabacBMode) is_direct() bool {
	return mode == .skip || mode == .direct
}

fn (mode AvcCabacBMode) intra_kind() AvcCabacIntraKind {
	return match mode {
		.intra_nxn { .nxn }
		.intra_i16 { .i16 }
		else { .none }
	}
}

struct AvcCabacBState {
	AvcCabacIState
	mode AvcCabacBMode
}

fn (state AvcCabacBState) skip_neighbor() bool {
	return state.pattern.present && state.mode != .skip
}

fn (state AvcCabacBState) type_neighbor() bool {
	return state.pattern.present && !state.mode.is_direct()
}

struct AvcCabacBType {
	mode AvcCabacBMode
	code int // Table 7-14, first I16 code before its suffix, or -1 for B_Skip.
}

fn (mut models AvcCabacModels) b_mode(mut a AvcCabac, mut skip AvcCabacSkipContexts,
	left AvcCabacBState, above AvcCabacBState, pos int) !AvcCabacBType {
	if skip.read(mut a, left.skip_neighbor(), above.skip_neighbor())! {
		return AvcCabacBType{.skip, -1}
	}
	// Tables 9-37, 9-39 and 9-41.
	if models.bin(mut a, 27 + int(left.type_neighbor()) + int(above.type_neighbor()))! == 0 {
		return AvcCabacBType{.direct, 0}
	}
	if models.bin(mut a, 30)! == 0 {
		return if models.bin(mut a, 32)! == 0 {
			AvcCabacBType{.l0, 1}
		} else {
			AvcCabacBType{.l1, 2}
		}
	}
	mut suffix := models.bin(mut a, 31)!
	for _ in 0 .. 3 {
		suffix = 2 * suffix + models.bin(mut a, 32)!
	}
	match suffix {
		0 {
			return AvcCabacBType{.bi, 3}
		}
		13 {
			// The B prefix reuses context 32 for the first intra bin.
			if models.bin(mut a, 32)! == 0 {
				return AvcCabacBType{.intra_nxn, 23}
			}
			if a.terminate()! == 1 {
				return error('High AVC CABAC B I_PCM is unsupported at macroblock ${pos}')
			}
			return AvcCabacBType{.intra_i16, 24}
		}
		14 {
			return AvcCabacBType{.split, 11}
		}
		15 {
			return AvcCabacBType{.sub8, 22}
		}
		else {
			code := if suffix < 8 { suffix + 3 } else { 2 * suffix + models.bin(mut a, 32)! - 4 }
			return AvcCabacBType{.split, code}
		}
	}
}

// Table 7-14: each consecutive even/odd pair uses the same lists and
// differs only in its 16x8 (top/bottom) or 8x16 (left/right) geometry.
const avc_b_split_lists = [
	[AvcCabacBMode.l0, AvcCabacBMode.l0]!,
	[AvcCabacBMode.l1, AvcCabacBMode.l1]!,
	[AvcCabacBMode.l0, AvcCabacBMode.l1]!,
	[AvcCabacBMode.l1, AvcCabacBMode.l0]!,
	[AvcCabacBMode.l0, AvcCabacBMode.bi]!,
	[AvcCabacBMode.l1, AvcCabacBMode.bi]!,
	[AvcCabacBMode.bi, AvcCabacBMode.l0]!,
	[AvcCabacBMode.bi, AvcCabacBMode.l1]!,
	[AvcCabacBMode.bi, AvcCabacBMode.bi]!,
]!

struct AvcBPartition {
	geometry AvcPartition
	mode     AvcCabacBMode
}

struct AvcBPartitions {
	parts      [4]AvcBPartition
	count      int
	has_direct bool
}

fn (kind AvcCabacBType) explicit_partitions(pos int, width int) AvcBPartitions {
	mut parts := [4]AvcBPartition{}
	if kind.mode != .split {
		parts[0] = AvcBPartition{avc_p_partition(pos, width, 0, 0), kind.mode}
		return AvcBPartitions{parts, 1, false}
	}
	lists := avc_b_split_lists[(kind.code - 4) / 2]
	shape := u32(1 + (kind.code & 1))
	for index in 0 .. 2 {
		parts[index] = AvcBPartition{avc_p_partition(pos, width, shape, index), lists[index]}
	}
	return AvcBPartitions{parts, 2, false}
}

// Tables 9-38/39/41. Decode the entire subtype before classifying it,
// so the smaller unsupported sizes cannot alias any supported 8x8 mode.
fn (mut models AvcCabacModels) b_subtype(mut a AvcCabac) !int {
	if models.bin(mut a, 36)! == 0 {
		return 0
	}
	if models.bin(mut a, 37)! == 0 {
		return 1 + models.bin(mut a, 39)!
	}
	high := models.bin(mut a, 38)! != 0
	if high && models.bin(mut a, 39)! == 1 {
		return 11 + models.bin(mut a, 39)!
	}
	first := models.bin(mut a, 39)!
	second := models.bin(mut a, 39)!
	base := if high { 7 } else { 3 }
	return base + 2 * first + second
}

fn (mut models AvcCabacModels) b_partitions(mut a AvcCabac, kind AvcCabacBType,
	pos int, width int) !AvcBPartitions {
	if kind.mode != .sub8 && !kind.mode.is_direct() {
		return kind.explicit_partitions(pos, width)
	}
	mut parts := [4]AvcBPartition{}
	mut has_direct := false
	for region in 0 .. 4 {
		mode := if kind.mode == .sub8 {
			subtype := models.b_subtype(mut a)!
			match subtype {
				0 {
					AvcCabacBMode.direct
				}
				1 {
					AvcCabacBMode.l0
				}
				2 {
					AvcCabacBMode.l1
				}
				3 {
					AvcCabacBMode.bi
				}
				else {
					return error('High AVC CABAC B_8x8 subtype ${subtype} is unsupported at macroblock ${pos} region ${region}')
				}
			}
		} else {
			AvcCabacBMode.direct
		}
		has_direct = has_direct || mode == .direct
		parts[region] = AvcBPartition{avc_p_subpartition(pos, width, region, 8, 8, 0), mode}
	}
	return AvcBPartitions{parts, 4, has_direct}
}

fn avc_b_motion_grids(width int, height int) [2]AvcMotionGrid {
	return [avc_motion_grid(width, height), avc_motion_grid(width, height)]!
}

struct AvcBPartDeltas {
	vectors    [4][2]AvcMotion // Partition, then reference list.
	l0_indices [4]u8
}

fn (mut models AvcCabacModels) b_mvd(mut a AvcCabac, partitions AvcBPartitions,
	l0_active int, mut deltas [2]AvcMotionGrid) !AvcBPartDeltas {
	mut vectors := [4][2]AvcMotion{}
	mut l0_indices := [4]u8{}
	// All explicit L0 indices precede any MVD. Direct, skip and unused
	// partitions leave ref_idx zero in this syntax grid.
	if l0_active == 2 {
		for index in 0 .. partitions.count {
			part := partitions.parts[index]
			if !part.mode.uses(0) {
				continue
			}
			x := part.geometry.x / 4
			y := part.geometry.y / 4
			ref_idx := models.ref_index(mut a, deltas[0].at(x - 1, y).ref_idx, deltas[0].at(x,
				y - 1).ref_idx, l0_active)!
			l0_indices[index] = ref_idx
			deltas[0].store_cell(part.geometry, AvcMotionCell{ ref_idx: ref_idx })
		}
	}
	// Read every partition for L0 before the first for L1.
	for list in 0 .. 2 {
		for index in 0 .. partitions.count {
			part := partitions.parts[index]
			if !part.mode.uses(list) {
				continue
			}
			x := part.geometry.x / 4
			y := part.geometry.y / 4
			left := deltas[list].at(x - 1, y).vector
			above := deltas[list].at(x, y - 1).vector
			mvd := AvcMotion{
				x: models.mvd(mut a, 40, avc_abs_diff(left.x, 0) + avc_abs_diff(above.x, 0))!
				y: models.mvd(mut a, 47, avc_abs_diff(left.y, 0) + avc_abs_diff(above.y, 0))!
			}
			deltas[list].store_cell(part.geometry, AvcMotionCell{
				vector:  mvd
				ref_idx: if list == 0 { l0_indices[index] } else { u8(0) }
			})
			vectors[index][list] = mvd
		}
	}
	return AvcBPartDeltas{vectors, l0_indices}
}

fn avc_b_predict_motion(mode AvcCabacBMode, part AvcPartition, deltas [2]AvcMotion,
	l0_idx u8, mut motion [2]AvcMotionGrid) [2]AvcMotion {
	mut vectors := [2]AvcMotion{}
	for list in 0 .. 2 {
		if mode.uses(list) {
			ref_idx := if list == 0 { l0_idx } else { u8(0) }
			pred := motion[list].predict(part, false, ref_idx)
			vectors[list] = AvcMotion{pred.x + deltas[list].x, pred.y + deltas[list].y}
		}
	}
	avc_b_store_motion(mode, part, vectors, l0_idx, mut motion)
	return vectors
}

fn avc_b_store_motion(mode AvcCabacBMode, part AvcPartition, vectors [2]AvcMotion,
	l0_idx u8, mut motion [2]AvcMotionGrid) {
	for list in 0 .. 2 {
		if mode.uses(list) {
			motion[list].store_cell(part, AvcMotionCell{
				vector:  vectors[list]
				ready:   true
				ref_idx: if list == 0 { l0_idx } else { u8(0) }
			})
		} else {
			// An unused list has refIdx=-1. Its neighbour is still
			// spatially available for the above-right replacement rule.
			motion[list].store_cell(part, AvcMotionCell{ ready: true, intra: true })
		}
	}
}

fn avc_b_partition_predictions(partitions AvcBPartitions, pos int, width int,
	collocated u8, mvds AvcBPartDeltas, mut motion [2]AvcMotionGrid) [4]AvcBPrediction {
	mut predictions := [4]AvcBPrediction{}
	// A direct subtype uses the whole macroblock's external neighbours,
	// regardless of its position relative to explicit siblings.
	spatial := if partitions.has_direct {
		avc_b_spatial_prediction(avc_p_partition(pos, width, 0, 0), motion)
	} else {
		AvcBPrediction{}
	}
	for index in 0 .. partitions.count {
		part := partitions.parts[index]
		if part.mode == .direct {
			vectors := spatial.region_vectors(collocated, index)
			avc_b_store_motion(spatial.mode, part.geometry, vectors, spatial.l0_idx, mut
				motion)
			predictions[index] = AvcBPrediction{spatial.mode, vectors, spatial.l0_idx}
		} else {
			l0_idx := mvds.l0_indices[index]
			vectors := avc_b_predict_motion(part.mode, part.geometry, mvds.vectors[index],
				l0_idx, mut motion)
			predictions[index] = AvcBPrediction{part.mode, vectors, l0_idx}
		}
	}
	return predictions
}

struct AvcBWeights {
	l0 int = 32
	l1 int = 32
}

// 8.2.1 and 8.4.2.3.2. Differences must fit the normative signed range
// before clipping. The decoder uses short-term anchors exclusively.
fn avc_b_clipped_poc_delta(a int, b int) !int {
	delta := i64(a) - i64(b)
	if delta < -32768 || delta > 32767 {
		return error('AVC B picture order difference exceeds signed 16-bit range')
	}
	return avc_clip(int(delta) + 128, 255) - 128
}

fn avc_b_implicit_weights(past int, current int, future int) !AvcBWeights {
	td := avc_b_clipped_poc_delta(future, past)!
	tb := avc_b_clipped_poc_delta(current, past)!
	if td == 0 {
		return AvcBWeights{}
	}
	tx := (16384 + avc_abs_diff(td / 2, 0)) / td
	distance := avc_clip(((tb * tx + 32) >> 6) + 1024, 2047) - 1024
	w1 := distance >> 2
	if w1 < -64 || w1 > 128 {
		return AvcBWeights{}
	}
	return AvcBWeights{64 - w1, w1}
}

// The default 32:32 weights give the same rounded average as §8.4.2.3.1.
fn (weights AvcBWeights) sample(a u8, b u8) u8 {
	return u8(avc_clip((weights.l0 * int(a) + weights.l1 * int(b) + 32) >> 6, 255))
}

fn (weights AvcBWeights) combine(part AvcPartition, stride int, packed []u8, mut output []u8) {
	for row in 0 .. part.height {
		dst := (part.y + row) * stride + part.x
		src := row * part.width
		for x in 0 .. part.width {
			output[dst + x] = weights.sample(output[dst + x], packed[src + x])
		}
	}
}

struct AvcBBlend {
	l0_pocs     [2]int
	current_poc int
	l1_poc      int
	implicit    bool
mut:
	weights [2]AvcBWeights = [2]AvcBWeights{init: AvcBWeights{}}
	ready   [2]bool
	y       []u8 = []u8{len: 256}
	cb      []u8 = []u8{len: 64}
	cr      []u8 = []u8{len: 64}
}

fn (mut blend AvcBBlend) predict(anchors [2]VideoFrame, part AvcPartition,
	prediction AvcBPrediction, policy AvcMotionPolicy,
	mut y AvcPlane, mut cb AvcPlane, mut cr AvcPlane) ! {
	list := int(prediction.mode == .l1)
	avc_predict_partition(anchors[list], part, prediction.vectors[list], policy, mut y.pixels, mut
		cb.pixels, mut cr.pixels)!
	if prediction.mode == .bi {
		// Leave the POC difference unused until the first Bi partition.
		idx := prediction.l0_idx
		if blend.implicit && !blend.ready[idx] {
			blend.weights[idx] = avc_b_implicit_weights(blend.l0_pocs[idx], blend.current_poc,
				blend.l1_poc)!
			blend.ready[idx] = true
		}
		avc_predict_partition_into(anchors[1], part, prediction.vectors[1], policy, true, mut
			blend.y, mut blend.cb, mut blend.cr)!
		chroma := AvcPartition{part.x / 2, part.y / 2, part.width / 2, part.height / 2}
		blend.weights[idx].combine(part, y.stride, blend.y, mut y.pixels)
		blend.weights[idx].combine(chroma, cb.stride, blend.cb, mut cb.pixels)
		blend.weights[idx].combine(chroma, cr.stride, blend.cr, mut cr.pixels)
	}
}

fn avc_cabac_b_picture(nal []u8, sample Sample, sps Sps, pps Pps, reference AvcReference,
	options AvcDecoderOptions) !AvcDecodedPicture {
	is_reference := nal[0] & 0x60 != 0
	if sample.sync {
		if is_reference {
			return error('AVC reference B is not a sync picture')
		}
		return error('AVC non-reference B is not a sync picture')
	}
	mut header := avc_cabac_vcl_reader(nal)!
	slice := avc_cabac_b_header(mut header, sps, pps, reference, is_reference)!
	past, future := slice.reference_slots[0], slice.reference_slots[1]
	second_past := if slice.second_l0 >= 0 { slice.second_l0 } else { past }
	width := sps.mb_width * 16
	height := sps.mb_height * 16
	for slot in [past, second_past, future]! {
		anchor := reference.frames[slot]
		if anchor.width != width || anchor.height != height || anchor.y.len != width * height
			|| anchor.cb.len != width * height / 4 || anchor.cr.len != width * height / 4 {
			return error('invalid stored AVC B reference plane geometry')
		}
	}
	blocks := sps.mb_width * sps.mb_height
	mut a := avc_cabac_start(header, avc_cabac_single_slice_budget(nal.len, blocks)!)!
	if options.allow_x264_cabac_padding_bit {
		a.padding_policy = .x264_b
	}
	mut models := avc_cabac_b_models(slice.qp)
	mut skip := avc_cabac_skip_contexts(.b, 0, slice.qp)!
	mut y := avc_plane(sps.mb_width, sps.mb_height, 16)
	mut cb := avc_plane(sps.mb_width, sps.mb_height, 8)
	mut cr := avc_plane(sps.mb_width, sps.mb_height, 8)
	mut deltas := avc_b_motion_grids(sps.mb_width, sps.mb_height)
	mut motion := avc_b_motion_grids(sps.mb_width, sps.mb_height)
	// Reuse one predictor buffer for each partition.
	mut blend := AvcBBlend{
		l0_pocs:     [reference.pocs[past].first_field(), reference.pocs[second_past].first_field()]!
		current_poc: slice.poc.first_field()
		l1_poc:      reference.pocs[future].first_field()
		implicit:    pps.weighted_bipred == 2
	}
	mut states := []AvcCabacBState{len: blocks}
	mut modes := []u8{len: blocks * 16, init: avc_intra4_dc}
	mut filter_intra := []bool{len: blocks}
	mut filter_qps := []u8{len: blocks}
	mut filter_transforms := []bool{len: blocks}
	mut qp := slice.qp
	mut previous_delta := 0
	for pos in 0 .. blocks {
		x := pos % sps.mb_width
		row := pos / sps.mb_width
		left := if x > 0 { states[pos - 1] } else { AvcCabacBState{} }
		above := if row > 0 { states[pos - sps.mb_width] } else { AvcCabacBState{} }
		mb_type := models.b_mode(mut a, mut skip, left, above, pos)!
		mode := mb_type.mode
		neighbors := AvcCabacINeighbors{left.AvcCabacIState, above.AvcCabacIState}
		intra := mode.intra_kind()
		if intra != .none {
			if pps.constrained_intra {
				return error('High AVC CABAC constrained intra prediction in B is unsupported at macroblock ${pos}')
			}
			state, next_qp, delta := avc_cabac_apply_intra(mut a, mut models, intra, pps,
				.b, neighbors, x, row, qp, previous_delta, mut modes, mut y, mut cb, mut
				cr)!
			qp = next_qp
			previous_delta = delta
			states[pos] = AvcCabacBState{
				AvcCabacIState: state
				mode:           mode
			}
			filter_intra[pos] = true
			// Intra is spatially available in both grids, with no reference.
			avc_b_store_motion(mode, avc_p_partition(pos, sps.mb_width, 0, 0), [2]AvcMotion{},
				0, mut motion)
		} else {
			partitions := models.b_partitions(mut a, mb_type, pos, sps.mb_width)!
			// A change in direct inference would affect transform signalling.
			collocated := if partitions.has_direct {
				avc_b_direct_colocated(slice, sps, reference, pos)!
			} else {
				u8(0)
			}
			mvds := models.b_mvd(mut a, partitions, slice.active_l0(), mut deltas)!

			res := if mode == .skip {
				AvcCabacInterResidual{}
			} else {
				models.inter_residual(mut a, pps.transform8x8, neighbors, previous_delta) or {
					return error('High AVC CABAC B residual at macroblock ${pos}: ${err.msg()}')
				}
			}
			qp = avc_qp_after_delta(qp, res.qp_delta)
			previous_delta = res.qp_delta
			predictions := avc_b_partition_predictions(partitions, pos, sps.mb_width,
				collocated, mvds, mut motion)
			for index in 0 .. partitions.count {
				prediction := predictions[index]
				anchors := [reference.frames[slice.l0_slot(prediction.l0_idx)], reference.frames[future]]!
				blend.predict(anchors, partitions.parts[index].geometry, prediction, sps.motion, mut
					y, mut cb, mut cr)!
			}
			res.reconstruct(x, row, qp, pps.chroma_qp_offset, mut y, mut cb, mut cr)!
			states[pos] = AvcCabacBState{
				AvcCabacIState: res.state()
				mode:           mode
			}
		}
		filter_qps[pos] = u8(qp)
		filter_transforms[pos] = states[pos].transform8x8
		a.end_macroblock(pos + 1 == blocks)!
	}
	if slice.deblock.enabled {
		picture := AvcDeblockPicture{
			width:        sps.mb_width
			height:       sps.mb_height
			qps:          filter_qps
			intra_mbs:    filter_intra
			transform8x8: filter_transforms
			luma_counts:  y.counts
			motion_cells: motion[0].cells
			motion_l1:    motion[1].cells
		}
		slice.deblock.plane(mut y, picture, 0)
		slice.deblock.plane(mut cb, picture, pps.chroma_qp_offset)
		slice.deblock.plane(mut cr, picture, pps.chroma_qp_offset)
	}
	col_zero := if is_reference && sps.direct_8x8 {
		avc_colocated_zero_masks(motion[0], motion[1], sps.mb_width, sps.mb_height)
	} else {
		[]u8{}
	}
	return AvcDecodedPicture{
		frame:    avc_cabac_frame(sample, width, height, y.pixels, cb.pixels, cr.pixels)
		poc:      slice.poc
		col_zero: col_zero
		marking:  slice.marking
	}
}
