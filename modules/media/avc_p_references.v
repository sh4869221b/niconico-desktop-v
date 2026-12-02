module media

struct AvcPReferenceCommand {
	add        bool
	difference int
}

struct AvcPReferenceModifications {
mut:
	commands [max_avc_cabac_references]AvcPReferenceCommand
	count    int
}

// 7.4.3.1: a set flag requires at least one command, followed by idc 3.
fn avc_p_reference_modifications(mut r Bits, active int, max_pic_num int) !AvcPReferenceModifications {
	mut modifications := AvcPReferenceModifications{}
	for index in 0 .. active {
		idc := r.ue()!
		if idc == 3 {
			if index == 0 {
				return error('AVC P reference list modification is empty')
			}
			return modifications
		}
		if idc == 2 {
			return error('AVC P long-term reference list modification is unsupported')
		}
		if idc > 1 {
			return error('invalid AVC P reference list modification idc')
		}
		minus1 := r.ue()!
		if minus1 >= u32(max_pic_num) {
			return error('AVC P reference list modification difference exceeds MaxPicNum')
		}
		modifications.commands[index] = AvcPReferenceCommand{idc == 1, int(minus1) + 1}
		modifications.count++
	}
	if r.ue()! != 3 {
		return error('AVC P reference list modification exceeds the active reference count')
	}
	return modifications
}

const avc_missing_reference = u8(max_avc_cabac_references)

// 8.2.4.3.1: modification is local to this slice. A discarded frame_num
// leaves a hole, so PicNum is resolved using the stored frame numbers.
fn (modifications AvcPReferenceModifications) slots(active int, reference AvcReference,
	max_pic_num int) ![max_avc_cabac_references]u8 {
	mut slots := reference.short_term_slots(max_pic_num)
	for index in active .. slots.len {
		slots[index] = avc_missing_reference
	}
	curr := int(reference.next_frame)
	mut pred := curr
	for index in 0 .. modifications.count {
		command := modifications.commands[index]
		step := if command.add { command.difference } else { -command.difference }
		pred = (pred + step + max_pic_num) % max_pic_num
		pic_num := if pred > curr { pred - max_pic_num } else { pred }
		slot := reference.short_term_slot(i64(pic_num), max_pic_num) or {
			return error('AVC P reference list modification selects a missing short-term picture')
		}

		// Insert at the current index and remove duplicates only from the suffix.
		// The already selected prefix may contain another entry for the same picture.
		previous := slots
		slots[index] = u8(slot)
		mut next := index + 1
		for tail in index .. active {
			if next == active {
				break
			}
			if previous[tail] != u8(slot) {
				slots[next] = previous[tail]
				next++
			}
		}
		for tail in next .. active {
			slots[tail] = avc_missing_reference
		}
	}
	for index in 0 .. active {
		if slots[index] == avc_missing_reference {
			return error('AVC P active reference list is incomplete')
		}
	}
	return slots
}
