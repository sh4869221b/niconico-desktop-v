module media

struct AvcReferenceMarking {
	adaptive     bool
	remove_slots [2]int = [-1, -1]!
}

// Construct the nested default through a value so V 0.5.3 does not emit
// a C array expression as a compound initializer for a picture result.
fn default_avc_reference_marking() AvcReferenceMarking {
	return AvcReferenceMarking{
		remove_slots: [-1, -1]!
	}
}

// 8.2.4.1: this decoder retains only complete short-term reference frames.
fn (reference AvcReference) pic_num(slot int, max_pic_num int) int {
	number := int(reference.frame_nums[slot])
	return if reference.frame_nums[slot] > reference.next_frame {
		number - max_pic_num
	} else {
		number
	}
}

fn (reference AvcReference) short_term_slot(pic_num i64, max_pic_num int) ?int {
	for slot in 0 .. reference.count {
		if i64(reference.pic_num(slot, max_pic_num)) == pic_num {
			return slot
		}
	}
	return none
}

// 8.2.4.2.1 sorts P's initial list by descending PicNum.
fn (reference AvcReference) short_term_slots(max_pic_num int) [max_avc_cabac_references]u8 {
	mut slots := [max_avc_cabac_references]u8{init: avc_missing_reference}
	for slot in 0 .. reference.count {
		mut index := slot
		pic_num := reference.pic_num(slot, max_pic_num)
		for index > 0 && reference.pic_num(slots[index - 1], max_pic_num) < pic_num {
			slots[index] = slots[index - 1]
			index--
		}
		slots[index] = u8(slot)
	}
	return slots
}

// 8.2.5.4.1: resolve the signed PicNum against the old DPB. The plan is
// applied only after the current picture has passed reconstruction and termination.
fn avc_reference_b_marking(mut r Bits, reference AvcReference, max_pic_num int,
	capacity int) !AvcReferenceMarking {
	if r.read(1)! == 0 {
		return AvcReferenceMarking{}
	}
	command := r.ue()!
	if command == 0 {
		if reference.count >= capacity {
			return error('AVC reference B adaptive marking exceeds the reference budget')
		}
		return AvcReferenceMarking{
			adaptive: true
		}
	}
	return reference.mmco1_removals(avc_mmco1_differences(mut r, command, 'B')!, max_pic_num,
		'B')
}

// 7.3.3.3: this subset accepts up to two short-term removals and their terminator.
fn avc_mmco1_differences(mut r Bits, first_command u32, kind string) ![2]i64 {
	mut command := first_command
	mut differences := [2]i64{}
	for index in 0 .. differences.len {
		if command != 1 {
			return error('AVC reference ${kind} marking operation is unsupported')
		}
		differences[index] = i64(r.ue()!) + 1
		command = r.ue()!
		if command == 0 {
			return differences
		}
	}
	return error('AVC reference ${kind} supports at most two MMCO 1 commands before termination')
}

// Both PicNums are relative to the same current frame_num. Plan against
// immutable old slots, and reject a second removal of an already marked slot.
fn (reference AvcReference) mmco1_removals(differences [2]i64, max_pic_num int, kind string) !AvcReferenceMarking {
	mut slots := [2]int{init: -1}
	for index, difference in differences {
		if difference == 0 {
			break
		}
		target := i64(reference.next_frame) - difference
		slot := reference.short_term_slot(target, max_pic_num) or {
			return error('AVC reference ${kind} MMCO 1 targets an unavailable short-term picture')
		}
		if index == 1 && slot == slots[0] {
			return error('AVC reference ${kind} MMCO 1 repeats a short-term target')
		}
		slots[index] = slot
	}
	return AvcReferenceMarking{
		adaptive:     differences[0] != 0
		remove_slots: slots
	}
}
