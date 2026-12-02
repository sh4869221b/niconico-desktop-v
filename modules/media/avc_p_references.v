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

// 8.2.4.3.1: modification is local to this slice. The DPB remains in
// descending PicNum order because the supported short-term frame_nums are consecutive.
fn (modifications AvcPReferenceModifications) slots(active int, retained int, curr int,
	max_pic_num int) ![max_avc_cabac_references]u8 {
	mut slots := [max_avc_cabac_references]u8{init: avc_missing_reference}
	for index in 0 .. active {
		if index < retained {
			slots[index] = u8(index)
		}
	}

	mut pred := curr
	for index in 0 .. modifications.count {
		command := modifications.commands[index]
		step := if command.add { command.difference } else { -command.difference }
		pred = (pred + step + max_pic_num) % max_pic_num
		pic_num := if pred > curr { pred - max_pic_num } else { pred }
		slot := curr - pic_num - 1
		if slot < 0 || slot >= retained {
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
