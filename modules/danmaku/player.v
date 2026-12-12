module danmaku

struct ScheduledComment {
	row         int
	lane        int
	duration_ms i64
}

pub struct ActiveComment {
pub:
	comment     Comment
	lane        int
	age_ms      i64
	duration_ms i64
}

pub fn (item ActiveComment) progress() f64 {
	if item.duration_ms <= 0 {
		return 0
	}
	return f64(item.age_ms) / f64(item.duration_ms)
}

pub struct Frame {
pub:
	position_ms i64
	active      []ActiveComment
	list_cursor ?int
}

// Player is owned by one UI thread. Its immutable Timeline can be reused by
// another player with a separate follow state and block list.
pub struct Player {
	timeline Timeline
mut:
	blocked  map[string]bool
	visible  []int
	schedule []ScheduledComment
	position i64
	cursor   int  = -1
	follow   bool = true
}

pub fn new_player(timeline Timeline) Player {
	mut player := Player{ timeline: timeline }
	player.rebuild()
	return player
}

fn lane_range(placement Placement) (int, int, i64) {
	return match placement {
		.scrolling { 0, scrolling_lanes, scrolling_duration_ms }
		.top { scrolling_lanes, scrolling_lanes + top_lanes, fixed_duration_ms }
		.bottom { scrolling_lanes + top_lanes, max_active_comments, fixed_duration_ms }
	}
}

fn (mut player Player) rebuild() {
	anchor := if player.cursor >= 0 { player.visible[player.cursor] } else { -1 }
	mut visible := []int{cap: player.timeline.rows.len}
	mut schedule := []ScheduledComment{}
	mut lane_end := [max_active_comments]i64{}

	for row, comment in player.timeline.rows {
		if comment.user_key in player.blocked {
			continue
		}
		visible << row
		first, end, duration := lane_range(comment.style.placement)
		for slot in first .. end {
			if comment.position_ms >= lane_end[slot] {
				lane_end[slot] = comment.position_ms + duration
				schedule << ScheduledComment{
					row:         row
					lane:        slot - first
					duration_ms: duration
				}
				break
			}
		}
	}
	player.visible = visible
	player.schedule = schedule
	player.cursor = if player.follow {
		player.cursor_at_position()
	} else {
		player.cursor_for_row(anchor)
	}
}

fn (player &Player) cursor_for_row(row int) int {
	if row < 0 {
		return -1
	}
	mut lo := 0
	mut hi := player.visible.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if player.visible[mid] < row {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return if lo < player.visible.len && player.visible[lo] == row { lo } else { -1 }
}

fn (player &Player) cursor_at_position() int {
	mut lo := 0
	mut hi := player.visible.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if player.timeline.rows[player.visible[mid]].position_ms <= player.position {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo - 1
}

fn (player &Player) first_scheduled_after(position i64) int {
	mut lo := 0
	mut hi := player.schedule.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if player.timeline.rows[player.schedule[mid].row].position_ms <= position {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

fn (player &Player) active_comments() []ActiveComment {
	first := player.first_scheduled_after(player.position - scrolling_duration_ms)
	mut active := []ActiveComment{}
	for i in first .. player.schedule.len {
		item := player.schedule[i]
		comment := player.timeline.rows[item.row]
		age := player.position - comment.position_ms
		if age < 0 {
			break
		}
		if age < item.duration_ms {
			active << ActiveComment{
				comment:     comment
				lane:        item.lane
				age_ms:      age
				duration_ms: item.duration_ms
			}
		}
	}
	return active
}

// frame returns the overlay and current list cursor for the playback position.
pub fn (player &Player) frame() Frame {
	return Frame{
		position_ms: player.position
		active:      player.active_comments()
		list_cursor: if player.cursor >= 0 { ?int(player.cursor) } else { none }
	}
}

// seek accepts both playback ticks and discontinuous seeks, in milliseconds.
pub fn (mut player Player) seek(position_ms i64) Frame {
	player.position = if position_ms < 0 {
		i64(0)
	} else if position_ms > max_position_ms + scrolling_duration_ms {
		max_position_ms + scrolling_duration_ms
	} else {
		position_ms
	}
	if player.follow {
		player.cursor = player.cursor_at_position()
	}
	return player.frame()
}

// timeline_snapshot shares the immutable batch without copying player state.
pub fn (player &Player) timeline_snapshot() Timeline {
	return player.timeline
}

pub fn (player &Player) list_count() int {
	return player.visible.len
}

pub fn (player &Player) list_comment(index int) ?Comment {
	if index < 0 || index >= player.visible.len {
		return none
	}
	return player.timeline.rows[player.visible[index]]
}

pub fn (player &Player) following() bool {
	return player.follow
}

// set_follow freezes the cursor when disabled and aligns it to playback when enabled.
pub fn (mut player Player) set_follow(enabled bool) {
	player.follow = enabled
	if enabled {
		player.cursor = player.cursor_at_position()
	}
}

// select_list_row records a manual list position while follow is disabled.
pub fn (mut player Player) select_list_row(index int) ! {
	if player.follow || index < 0 || index >= player.visible.len {
		return ModelError{ kind: .invalid_cursor }
	}
	player.cursor = index
}

// Install a saved selection with a single schedule rebuild even on large lists.
pub fn (mut player Player) replace_blocked(keys map[string]bool) ! {
	if keys.len > max_blocked_users {
		return ModelError{ kind: .limit_exceeded }
	}
	for key, enabled in keys {
		if !enabled || key == '' || !valid_user_key(key) {
			return ModelError{ kind: .invalid_input }
		}
	}
	player.blocked = keys.clone()
	player.rebuild()
}

// set_user_blocked applies an exact opaque key across the list and overlay.
pub fn (mut player Player) set_user_blocked(key string, blocked bool) ! {
	if key == '' || !valid_user_key(key) {
		return ModelError{ kind: .invalid_input }
	}
	if (key in player.blocked) == blocked {
		return
	}
	if blocked {
		if player.blocked.len >= max_blocked_users {
			return ModelError{ kind: .limit_exceeded }
		}
		player.blocked[key] = true
	} else {
		player.blocked.delete(key)
	}
	player.rebuild()
}
