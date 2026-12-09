module media

struct AvcReferenceMarking {
	adaptive     bool
	remove_slots [2]int = [2]int{init: -1}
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
	mut command := r.ue()!
	if command == 0 {
		if reference.count >= capacity {
			return error('AVC reference B adaptive marking exceeds the reference budget')
		}
		return AvcReferenceMarking{
			adaptive: true
		}
	}
	mut slots := [2]int{init: -1}
	for index in 0 .. slots.len {
		if command != 1 {
			return error('AVC reference B marking operation is unsupported')
		}
		difference := i64(r.ue()!) + 1
		slot := reference.mmco1_slot(difference, max_pic_num, 'B')!
		if index == 1 && slot == slots[0] {
			return error('AVC reference B MMCO 1 repeats a short-term target')
		}
		slots[index] = slot
		command = r.ue()!
		if command == 0 {
			return AvcReferenceMarking{
				adaptive:     true
				remove_slots: slots
			}
		}
	}
	return error('AVC reference B supports at most two MMCO 1 commands before termination')
}

// 7.3.3.3: this subset accepts one short-term removal and its terminator.
fn avc_mmco1_difference(mut r Bits, command u32, kind string) !i64 {
	if command != 1 {
		return error('AVC reference ${kind} marking operation is unsupported')
	}
	difference := i64(r.ue()!) + 1
	if r.ue()! != 0 {
		return error('AVC reference ${kind} supports only one MMCO 1 before termination')
	}
	return difference
}

fn (reference AvcReference) mmco1_slot(difference i64, max_pic_num int, kind string) !int {
	target := i64(reference.next_frame) - difference
	return reference.short_term_slot(target, max_pic_num) or {
		return error('AVC reference ${kind} MMCO 1 targets an unavailable short-term picture')
	}
}

fn (reference AvcReference) mmco1_removal(difference i64, max_pic_num int, kind string) !AvcReferenceMarking {
	slot := reference.mmco1_slot(difference, max_pic_num, kind)!
	return AvcReferenceMarking{
		adaptive:     true
		remove_slots: [slot, -1]!
	}
}
