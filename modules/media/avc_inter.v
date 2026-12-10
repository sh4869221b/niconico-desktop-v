module media

const max_avc_cabac_mb_width = 40
const max_avc_cabac_mb_height = 23
const max_avc_cabac_macroblocks = max_avc_cabac_mb_width * max_avc_cabac_mb_height
const avc_720p_mb_width = 80
const avc_720p_mb_height = 45
const avc_1080p_mb_width = 120
const avc_1080p_mb_height = 68
const default_avc_cabac_references = 4
// Storage ceiling. Five coded 864x480 4:2:0 references retain 3,110,400 pixel bytes.
const max_avc_cabac_references = 5
const max_avc_flat_b_pictures = 3

// AvcDecoder decodes a single AVC track in decode order. Each successful
// reference picture advances its short-term reference window. Returned frames have independent planes.
pub struct AvcDecoder {
	track       Track
	length_size int
	sps         Sps
	pps         Pps
	options     AvcDecoderOptions
mut:
	reference            ?AvcReference
	b_between_references bool
	earlier_b_used       bool
	flat_b_count         int
	flat_b_last_poc      int
}

pub struct AvcDecoderOptions {
pub:
	// Allow the x264 flush bit only at the last bit of a compressed CABAC RBSP,
	// after validating the terminating bin and stop bit.
	allow_x264_cabac_padding_bit bool
	// Enable the bounded 854x480 High CABAC mode for explicit decoder callers.
	allow_avc_480p bool
	// Admit the diagnostic, uncropped 1280x720 High CABAC mode at level 3.1.
	allow_cabac_720p bool
	// Admit the diagnostic level-4.0 mode with the bottom cropped to 1080p.
	allow_cabac_1080p_probe bool
	// Allow five short-term pictures for the explicit 480p, High Level 3.1
	// POC type 2 I/P mode with no picture reordering or weighted prediction.
	allow_avc_480p_five_references bool
}

struct AvcReference {
mut:
	frames      [max_avc_cabac_references]VideoFrame // The first count entries are valid, newest first.
	count       int
	next_frame  u32
	frame_nums  [max_avc_cabac_references]u32
	pocs        [max_avc_cabac_references]AvcPoc0
	col_zero    [max_avc_cabac_references][]u8 // Per picture, one four-bit mask per macroblock.
	latest_b    bool
	b_group_end int // Highest pre-marking POC in the current reference B group.
}

struct AvcDecodedPicture {
	frame     VideoFrame
	poc       AvcPoc0
	col_zero  []u8
	marking   AvcReferenceMarking = default_avc_reference_marking()
	earlier_b bool
}

// new_avc_decoder opens the bounded Baseline I/P or up-to-40x23-macroblock High
// CABAC I4/I8/I16/I_PCM/P subset. High admits four short-term references and a
// bounded B subset with one active L1 entry and up to two active L0 entries.
// A reference B with three past pictures may use three L0 entries. An earlier non-reference
// B in the supported three-picture DPB may use one L0 entry and two L1 entries.
// Baseline admits one reference.
pub fn new_avc_decoder(track Track) !AvcDecoder {
	return new_avc_decoder_with_options(track, AvcDecoderOptions{})
}

// new_avc_decoder_with_options sets the decoder's access-unit policies explicitly.
pub fn new_avc_decoder_with_options(track Track, options AvcDecoderOptions) !AvcDecoder {
	if track.codec != .avc || track.id == 0 || track.timescale == 0 {
		return error('invalid AVC track')
	}
	length_size, sps, pps := avc_config(track.config, true)!
	experimental := options.allow_avc_480p && sps.mb_width == 54 && sps.mb_height == 30
		&& sps.crop == AvcCrop{ right: 5 }
	five_refs := options.allow_avc_480p_five_references && experimental && pps.cabac
		&& sps.level == 31 && sps.poc_bits == 0 && (sps.motion.max_reorder or { u32(1) }) == 0
		&& !pps.weighted_pred
	max_refs := if !pps.cabac {
		u32(1)
	} else if five_refs {
		u32(max_avc_cabac_references)
	} else {
		u32(default_avc_cabac_references)
	}
	if sps.max_refs == 0 || sps.max_refs > max_refs || pps.l0_default >= sps.max_refs {
		return error('AVC sequence exceeds the supported short-term reference budget')
	}
	if pps.cabac {
		standard := sps.mb_width <= max_avc_cabac_mb_width
			&& sps.mb_height <= max_avc_cabac_mb_height
			&& sps.mb_width * sps.mb_height <= max_avc_cabac_macroblocks
		admitted_720p := options.allow_cabac_720p && sps.mb_width == avc_720p_mb_width
			&& sps.mb_height == avc_720p_mb_height && sps.crop == AvcCrop{} && sps.level == 31
		admitted_1080p := options.allow_cabac_1080p_probe && sps.mb_width == avc_1080p_mb_width
			&& sps.mb_height == avc_1080p_mb_height && sps.crop == AvcCrop{bottom: 4} && sps.level == 40
		if !standard && !experimental && !admitted_720p && !admitted_1080p {
			return error('High AVC CABAC picture exceeds the supported macroblock dimensions')
		}
	} else if sps.mb_width * sps.mb_height > max_avc_intra_macroblocks {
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
		options:     options
	}
}

// decode reads one picture in decode order and returns it with its sample PTS.
// Callers present B-containing sequences in timestamp order. On an error, the
// reference state is preserved so a corrected sample or a new IDR can be retried.
pub fn (mut decoder AvcDecoder) decode(sample Sample) !VideoFrame {
	check_sample(decoder.track, sample, .avc)!
	nal := avc_sample_nal(sample, decoder.length_size)!
	if decoder.pps.cabac && (nal[0] == 0x01 || avc_single_b_slice(nal)) {
		reference := decoder.reference or {
			return error('High AVC B picture requires two decoded reference anchors')
		}

		is_reference := nal[0] & 0x60 != 0
		flat_b := !is_reference && !reference.latest_b && reference.count in [2, 3]
		if decoder.b_between_references {
			if !flat_b {
				return error('High AVC B supports only one picture between the same anchors')
			}
			if decoder.flat_b_count >= max_avc_flat_b_pictures {
				return error('High AVC supports at most three flat B pictures between the same anchors')
			}
		}
		picture := avc_cabac_b_picture(nal, sample, decoder.sps, decoder.pps, reference,
			decoder.options, decoder.earlier_b_used)!
		if is_reference {
			return decoder.store_avc_reference(picture, reference, true)
		}
		if picture.earlier_b {
			decoder.earlier_b_used = true
		} else {
			if flat_b {
				if decoder.flat_b_count > 0 && picture.poc.first_field() <= decoder.flat_b_last_poc {
					return error('High AVC flat B pictures must increase in picture order')
				}
				decoder.flat_b_count++
				decoder.flat_b_last_poc = picture.poc.last_field()
			}
			decoder.b_between_references = true
		}
		return if decoder.sps.crop == AvcCrop{} {
			picture.frame
		} else {
			picture.frame.cropped(decoder.sps.crop)
		}
	}
	mut previous := AvcReference{}
	picture := match nal[0] & 0x1f {
		5 {
			if decoder.pps.cabac {
				avc_cabac_idr(nal, sample, decoder.sps, decoder.pps, decoder.options)!
			} else {
				avc_idr(nal, sample, decoder.sps, decoder.pps, true)!
			}
		}
		1 {
			previous = decoder.reference or {
				return error('AVC P picture needs a decoded reference')
			}

			if decoder.pps.cabac {
				avc_cabac_p_picture(nal, sample, decoder.sps, decoder.pps, previous, decoder.options)!
			} else {
				avc_p_picture(nal, sample, decoder.sps, decoder.pps, previous)!
			}
		}
		else {
			return error('unsupported AVC picture NAL type')
		}
	}
	return decoder.store_avc_reference(picture, previous, false)
}

// Commit a fully decoded picture and its validated short-term marking plan.
// For IDR the caller supplies an empty previous window.
fn (mut decoder AvcDecoder) store_avc_reference(picture AvcDecodedPicture, previous AvcReference,
	is_b bool) !VideoFrame {
	max_pic_num := 1 << decoder.sps.frame_bits
	mut remove_slots := picture.marking.remove_slots
	if !picture.marking.adaptive && previous.count == int(decoder.sps.max_refs) {
		oldest := previous.short_term_slots(max_pic_num)
		remove_slots[0] = int(oldest[previous.count - 1])
	}
	mut kept := AvcReference{
		count:      1
		next_frame: (previous.next_frame + 1) % u32(max_pic_num)
		latest_b:   is_b
	}
	for slot in 0 .. previous.count {
		prior_poc := previous.pocs[slot].last_field()
		if is_b && (slot == 0 || prior_poc > kept.b_group_end) {
			kept.b_group_end = prior_poc
		}
		if slot == remove_slots[0] || slot == remove_slots[1] {
			continue
		}
		// Adaptive marking can keep a reference across an entire frame_num
		// cycle. Two kept pictures with the same PicNum are outside our DPB model.
		if previous.frame_nums[slot] == previous.next_frame {
			return error('AVC short-term reference frame_num is still live at wrap')
		}
		if kept.count >= int(decoder.sps.max_refs) {
			return error('AVC short-term reference marking exceeds the sequence budget')
		}
		kept.frames[kept.count] = previous.frames[slot]
		kept.pocs[kept.count] = previous.pocs[slot]
		kept.col_zero[kept.count] = previous.col_zero[slot]
		kept.frame_nums[kept.count] = previous.frame_nums[slot]
		kept.count++
	}
	frame := picture.frame
	// Prediction and filtering use the full coded frame. Crop only the independent output.
	mut reference_frame := frame
	output := if decoder.sps.crop == AvcCrop{} {
		reference_frame = VideoFrame{
			...frame
			y:  frame.y.clone()
			cb: frame.cb.clone()
			cr: frame.cr.clone()
		}
		frame
	} else {
		frame.cropped(decoder.sps.crop)
	}
	// Commit the pixels, frame number, POC and direct metadata together after validating the full slice.
	kept.frames[0] = reference_frame
	kept.frame_nums[0] = previous.next_frame
	kept.pocs[0] = picture.poc
	kept.col_zero[0] = picture.col_zero
	decoder.reference = kept
	decoder.b_between_references = false
	decoder.earlier_b_used = false
	decoder.flat_b_count = 0
	decoder.flat_b_last_poc = 0
	return output
}

fn (frame VideoFrame) cropped(crop AvcCrop) VideoFrame {
	width := frame.width - 2 * (crop.left + crop.right)
	height := frame.height - 2 * (crop.top + crop.bottom)
	return VideoFrame{
		...frame
		width:  width
		height: height
		y:      avc_crop_plane(frame.y, frame.width, crop.left * 2, crop.top * 2, width,
			height)
		cb:     avc_crop_plane(frame.cb, frame.width / 2, crop.left, crop.top, width / 2,
			height / 2)
		cr:     avc_crop_plane(frame.cr, frame.width / 2, crop.left, crop.top, width / 2,
			height / 2)
	}
}

fn avc_crop_plane(source []u8, stride int, left int, top int, width int, height int) []u8 {
	start := top * stride + left
	if width == stride {
		return source[start..start + width * height].clone()
	}
	mut packed := []u8{len: width * height}
	for row in 0 .. height {
		first := start + row * stride
		copy(mut packed[row * width..(row + 1) * width], source[first..first + width])
	}
	return packed
}

struct AvcPSliceHeader {
	qp                int
	deblock           AvcDeblock
	weights           AvcPredWeightTable
	poc               AvcPoc0Syntax
	active_refs       int
	modifications     AvcPReferenceModifications
	mmco1_differences [2]i64
}

// 7.3.3: frame_num and POC precede the reference-list syntax.
fn avc_p_header(mut r Bits, sps Sps, pps Pps, next_frame u32) !AvcPSliceHeader {
	first_mb := r.ue()!
	slice_type := r.ue()!
	if first_mb != 0 || slice_type !in [u32(0), 5] || r.ue()! != pps.id {
		return error('unsupported AVC P slice header')
	}
	if r.read(sps.frame_bits)! != next_frame {
		return error('AVC P frame_num does not follow its reference')
	}
	poc := avc_poc0_header(mut r, sps, pps)!
	active_minus1 := if r.read(1)! != 0 { r.ue()! } else { pps.l0_default }
	// 7.4.3 and 8.2.4.3.1: L0 indices and stored pictures have separate bounds.
	// Explicit CABAC list modification can put one live picture in several slots.
	exceeds_stored_limit := active_minus1 >= sps.max_refs
	// A validated five-picture sequence may use all five P list entries.
	list_limit := if sps.max_refs == max_avc_cabac_references {
		u32(max_avc_cabac_references)
	} else {
		u32(default_avc_cabac_references)
	}
	if active_minus1 >= list_limit || (exceeds_stored_limit && !pps.cabac) {
		return error('AVC P active reference count exceeds the sequence budget')
	}
	active_refs := int(active_minus1) + 1
	modifications := if r.read(1)! != 0 {
		if !pps.cabac {
			return error('AVC reference list modifications are unsupported')
		}
		avc_p_reference_modifications(mut r, active_refs, 1 << sps.frame_bits)!
	} else {
		if exceeds_stored_limit {
			return error('AVC P active reference count exceeds the sequence budget')
		}
		AvcPReferenceModifications{}
	}
	weights := if pps.weighted_pred {
		avc_pred_weight_table(mut r, active_refs)!
	} else {
		AvcPredWeightTable{}
	}
	mut mmco1_differences := [2]i64{}
	if r.read(1)! != 0 {
		if !pps.cabac {
			return error('AVC adaptive reference marking is unsupported')
		}
		command := r.ue()!
		mmco1_differences = avc_mmco1_differences(mut r, command, 'P')!
	}
	if pps.cabac && r.ue()! != 0 {
		return error('High AVC CABAC P requires cabac_init_idc 0')
	}
	qp := avc_slice_qp(mut r, pps)!
	deblock := avc_deblock_header(mut r, pps.deblocking_flag)!
	return AvcPSliceHeader{qp, deblock, weights, poc, active_refs, modifications, mmco1_differences}
}

struct AvcMotion {
	x int
	y int
}

struct AvcPartition {
	x      int
	y      int
	width  int
	height int
}

// Table 7-13 and 6.4.2.1: 16x8 is top then bottom; 8x16 is left then right.
fn avc_p_partition(mb int, mb_width int, mb_type u32, part_index int) AvcPartition {
	width := if mb_type == 2 { 8 } else { 16 }
	height := if mb_type == 1 { 8 } else { 16 }
	return AvcPartition{
		x:      (mb % mb_width) * 16 + if width == 8 { part_index * width } else { 0 }
		y:      (mb / mb_width) * 16 + if height == 8 { part_index * height } else { 0 }
		width:  width
		height: height
	}
}

// Table 7-17 and 6.4.2.2. The four 8x8 regions and the partitions
// within each region are both visited in raster order.
fn avc_p_subpartition(mb int, mb_width int, region int, width int, height int, index int) AvcPartition {
	cols := 8 / width
	return AvcPartition{
		x:      (mb % mb_width) * 16 + (region % 2) * 8 + (index % cols) * width
		y:      (mb / mb_width) * 16 + (region / 2) * 8 + (index / cols) * height
		width:  width
		height: height
	}
}

struct AvcMotionCell {
	vector  AvcMotion
	ready   bool
	intra   bool
	ref_idx u8
}

fn (cell AvcMotionCell) has_ref(index u8) bool {
	return cell.ready && !cell.intra && cell.ref_idx == index
}

struct AvcMotionGrid {
	stride int // Luma 4x4 blocks.
mut:
	cells []AvcMotionCell
}

fn avc_motion_grid(mb_width int, mb_height int) AvcMotionGrid {
	return AvcMotionGrid{
		stride: mb_width * 4
		cells:  []AvcMotionCell{len: mb_width * mb_height * 16}
	}
}

fn (grid AvcMotionGrid) at(x int, y int) AvcMotionCell {
	if x < 0 || x >= grid.stride || y < 0 || y >= grid.cells.len / grid.stride {
		return AvcMotionCell{}
	}
	return grid.cells[y * grid.stride + x]
}

fn (mut grid AvcMotionGrid) store(part AvcPartition, vector AvcMotion) {
	grid.store_cell(part, AvcMotionCell{ vector: vector, ready: true })
}

fn (mut grid AvcMotionGrid) store_cell(part AvcPartition, cell AvcMotionCell) {
	for y in part.y / 4 .. (part.y + part.height) / 4 {
		for x in part.x / 4 .. (part.x + part.width) / 4 {
			grid.cells[y * grid.stride + x] = cell
		}
	}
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

// 6.4.11.7, 8.4.1.1 and 8.4.1.3. Available intra cells have refIdx=-1.
fn (grid AvcMotionGrid) neighbors(part AvcPartition) (AvcMotionCell, AvcMotionCell, AvcMotionCell) {
	x := part.x / 4
	y := part.y / 4
	a := grid.at(x - 1, y)
	b := grid.at(x, y - 1)
	mut c := grid.at(x + part.width / 4, y - 1)
	if !c.ready {
		c = grid.at(x - 1, y - 1)
	}
	return a, b, c
}

fn (grid AvcMotionGrid) predict(part AvcPartition, skipped bool, ref_idx u8) AvcMotion {
	a, b, c := grid.neighbors(part)
	if skipped && (!a.ready || !b.ready || (a.has_ref(0) && a.vector == AvcMotion{})
		|| (b.has_ref(0) && b.vector == AvcMotion{})) {
		return AvcMotion{}
	}
	preferred := if part.width == 16 && part.height == 8 { // 16x8: B for the top, A for the bottom.
		if part.y % 16 == 0 { b } else { a }
	} else if part.width == 8 && part.height == 16 { // 8x16: A for the left, C (or D) for the right.
		if part.x % 16 == 0 { a } else { c }
	} else {
		AvcMotionCell{}
	}
	if preferred.has_ref(ref_idx) {
		return preferred.vector
	}
	return avc_motion_default(a, b, c, ref_idx)
}

fn avc_motion_default(a AvcMotionCell, b AvcMotionCell, c AvcMotionCell, ref_idx u8) AvcMotion {
	if !b.ready && !c.ready && a.ready {
		return a.vector
	}
	if int(a.has_ref(ref_idx)) + int(b.has_ref(ref_idx)) + int(c.has_ref(ref_idx)) == 1 {
		if a.has_ref(ref_idx) {
			return a.vector
		}
		if b.has_ref(ref_idx) {
			return b.vector
		}
		return c.vector
	}
	// An unavailable candidate contributes a zero vector to the median.
	return AvcMotion{
		x: avc_median(a.vector.x, b.vector.x, c.vector.x)
		y: avc_median(a.vector.y, b.vector.y, c.vector.y)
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

fn avc_predict_partition(reference VideoFrame, part AvcPartition, motion AvcMotion, policy AvcMotionPolicy,
	mut y []u8, mut cb []u8, mut cr []u8) ! {
	avc_predict_partition_into(reference, part, motion, policy, false, mut y, mut cb, mut
		cr)!
}

fn avc_predict_partition_into(reference VideoFrame, part AvcPartition, motion AvcMotion, policy AvcMotionPolicy,
	packed bool, mut y []u8, mut cb []u8, mut cr []u8) ! {
	if motion.x < -policy.max_x || motion.x >= policy.max_x || motion.y < -policy.max_y
		|| motion.y >= policy.max_y {
		return error('AVC motion vector exceeds level or VUI limits')
	}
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
	chroma := AvcPartition{
		x:      part.x / 2
		y:      part.y / 2
		width:  part.width / 2
		height: part.height / 2
	}
	if packed {
		avc_predict_plane_into(luma, part, motion, false, policy.allow_edges, 0, part.width, mut
			y)!
		avc_predict_plane_into(blue, chroma, motion, true, policy.allow_edges, 0, chroma.width, mut
			cb)!
		avc_predict_plane_into(red, chroma, motion, true, policy.allow_edges, 0, chroma.width, mut
			cr)!
	} else {
		avc_predict_plane(luma, part, motion, false, policy.allow_edges, mut y)!
		avc_predict_plane(blue, chroma, motion, true, policy.allow_edges, mut cb)!
		avc_predict_plane(red, chroma, motion, true, policy.allow_edges, mut cr)!
	}
}

fn avc_p_picture(nal []u8, sample Sample, sps Sps, pps Pps, reference AvcReference) !AvcDecodedPicture {
	// nal_rbsp also requires a nonzero nal_ref_idc (a reference picture).
	mut r := Bits{
		data: nal_rbsp(nal, 1)!
	}
	slice := avc_p_header(mut r, sps, pps, reference.next_frame)!
	poc := slice.poc.derive(sps.poc_bits, reference.pocs[0], false)!
	deblock := slice.deblock
	mut qp := slice.qp
	width := sps.mb_width * 16
	height := sps.mb_height * 16
	previous := reference.frames[0]
	if previous.width != width || previous.height != height || previous.y.len != width * height
		|| previous.cb.len != width * height / 4 || previous.cr.len != width * height / 4 {
		return error('invalid stored AVC reference plane geometry')
	}
	mut y := avc_plane(sps.mb_width, sps.mb_height, 16)
	mut cb := avc_plane(sps.mb_width, sps.mb_height, 8)
	mut cr := avc_plane(sps.mb_width, sps.mb_height, 8)
	blocks := sps.mb_width * sps.mb_height
	mut motion_grid := avc_motion_grid(sps.mb_width, sps.mb_height)
	mut filter_qps := []u8{len: if deblock.enabled { blocks } else { 0 }}
	mut pos := 0
	for pos < blocks {
		skip := r.ue()!
		if skip > u32(blocks - pos) {
			return error('AVC P skip run exceeds picture')
		}
		for _ in 0 .. int(skip) {
			part := avc_p_partition(pos, sps.mb_width, 0, 0)
			motion := motion_grid.predict(part, true, 0)
			avc_predict_partition(previous, part, motion, sps.motion, mut y.pixels, mut
				cb.pixels, mut cr.pixels)!
			motion_grid.store(part, motion)
			if deblock.enabled {
				filter_qps[pos] = u8(qp)
			}
			pos++
		}
		if pos == blocks {
			break
		}
		mb_type := r.ue()!
		if mb_type > 2 {
			return error('unsupported AVC P macroblock type')
		}
		partitions := if mb_type == 0 { 1 } else { 2 }
		for index in 0 .. partitions {
			part := avc_p_partition(pos, sps.mb_width, mb_type, index)
			predictor := motion_grid.predict(part, false, 0)
			motion := avc_motion_explicit(mut r, predictor)!
			avc_predict_partition(previous, part, motion, sps.motion, mut y.pixels, mut
				cb.pixels, mut cr.pixels)!
			motion_grid.store(part, motion)
		}
		qp = avc_inter_residual(mut r, pos % sps.mb_width, pos / sps.mb_width, qp, pps.chroma_qp_offset, mut
			y, mut cb, mut cr)!
		if deblock.enabled {
			filter_qps[pos] = u8(qp)
		}
		pos++
	}
	r.trailing_rbsp()!
	// Return the filtered reconstruction for both output and the next reference.
	if deblock.enabled {
		picture := AvcDeblockPicture{
			width:        sps.mb_width
			height:       sps.mb_height
			qps:          filter_qps
			luma_counts:  y.counts
			motion_cells: motion_grid.cells
		}
		deblock.plane(mut y, picture, 0)
		deblock.plane(mut cb, picture, pps.chroma_qp_offset)
		deblock.plane(mut cr, picture, pps.chroma_qp_offset)
	}
	return AvcDecodedPicture{
		frame: VideoFrame{
			width:     width
			height:    height
			y:         y.pixels
			cb:        cb.pixels
			cr:        cr.pixels
			pts:       sample.pts
			timescale: sample.timescale
		}
		poc:   poc
	}
}
