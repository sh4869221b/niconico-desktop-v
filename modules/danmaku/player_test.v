module danmaku

fn test_replace_blocked_updates_both_surfaces_preserving_manual_selection() {
	timeline := decode_comments('[{"position_ms":0,"text":"A","user_key":"a"},
		{"position_ms":0,"text":"B","user_key":"b"},{"position_ms":0,"text":"C","user_key":"c"}]')!
	mut player := new_player(timeline)
	player.set_follow(false)
	player.select_list_row(1)!
	player.replace_blocked({'a': true, 'c': true})!
	assert player.list_count() == 1
	assert player.frame().active.len == 1
	assert player.frame().active[0].comment.text == 'B'
	assert player.frame().list_cursor? == 0
	if _ := player.replace_blocked({'': true}) { assert false }
	assert player.list_count() == 1
	player.replace_blocked(map[string]bool{})!
	assert player.frame().list_cursor? == 1
	assert player.frame().active.len == 3
	assert !player.following()
}

fn test_seek_forward_and_backward_respects_half_open_interval() {
	timeline := decode_comments('[{"position_ms":4100,"text":"再開"},
		{"position_ms":100,"text":"流れる"},{"position_ms":100,"text":"固定","commands":["ue"]}]')!
	mut player := new_player(timeline)
	assert player.frame().list_cursor == none
	assert player.seek(99).active.len == 0
	start := player.seek(100)
	assert start.active.len == 2
	assert start.active[0].age_ms == 0
	assert start.list_cursor? == 1
	assert player.seek(3099).active.len == 2
	expired_top := player.seek(3100)
	assert expired_top.active.len == 1
	assert expired_top.active[0].progress() == 0.75
	assert player.seek(4099).active.len == 1
	lane_reused := player.seek(4100)
	assert lane_reused.active.len == 1
	assert lane_reused.active[0].comment.text == '再開'
	assert lane_reused.active[0].lane == 0
	assert player.seek(100) == start
	assert player.seek(-9223372036854775807).position_ms == 0
	assert player.seek(9223372036854775807).active.len == 0
}

fn test_position_endpoints_and_empty_timeline() {
	mut empty := new_player(decode_comments('[]')!)
	assert empty.seek(1000).active.len == 0
	assert empty.frame().list_cursor == none
	assert empty.list_comment(-1) == none
	assert empty.list_comment(0) == none

	mut player := new_player(decode_comments('[{"position_ms":0,"text":"先頭"},
		{"position_ms":${max_position_ms},"text":"末尾"}]')!)
	assert player.frame().list_cursor? == 0
	assert player.frame().active[0].age_ms == 0
	assert player.seek(max_position_ms).active[0].comment.text == '末尾'
	assert player.seek(max_position_ms + scrolling_duration_ms).active.len == 0
	assert player.frame().list_cursor? == 1
}

fn test_lane_caps_keep_extra_comments_in_list_and_do_not_pop_in() {
	mut rows := []string{}
	for placement, command in ['naka', 'ue', 'shita'] {
		limit := [scrolling_lanes, top_lanes, bottom_lanes][placement]
		for i in 0 .. limit + 1 {
			rows << '{"position_ms":10,"text":"合成-${placement}-${i}","commands":["${command}"]}'
		}
	}
	rows << '{"position_ms":4010,"text":"次に流れる"}'
	mut player := new_player(decode_comments('[' + rows.join(',') + ']')!)
	frame := player.seek(10)
	assert frame.active.len == max_active_comments
	assert player.list_count() == max_active_comments + 4
	assert frame.list_cursor? == max_active_comments + 2
	mut lanes := map[string]bool{}
	for item in frame.active {
		key := '${item.comment.style.placement}:${item.lane}'
		assert key !in lanes
		lanes[key] = true
	}
	assert player.seek(3010).active.len == scrolling_lanes
	assert player.seek(4010).active.len == 1
	assert player.frame().active[0].comment.text == '次に流れる'
	assert player.seek(10) == frame
}

fn test_blocking_rebuilds_overlay_and_list() {
	mut rows := []string{}
	for i in 0 .. scrolling_lanes {
		rows << '{"position_ms":0,"text":"非表示 ${i}","user_key":"fixture-A"}'
	}
	rows << '{"position_ms":0,"text":"表示","user_key":"fixture-a"}'
	rows << '{"position_ms":0,"text":"匿名"}'
	mut player := new_player(decode_comments('[' + rows.join(',') + ']')!)
	assert player.frame().active.len == scrolling_lanes
	player.set_user_blocked('fixture-A', true)!
	assert player.list_count() == 2
	assert player.frame().active.map(it.comment.text) == ['表示', '匿名']
	player.set_user_blocked('fixture-a', true)!
	assert player.frame().active.map(it.comment.text) == ['匿名']
	player.set_user_blocked('fixture-A', false)!
	assert player.list_count() == scrolling_lanes + 1
	if _ := player.set_user_blocked('', true) {
		assert false, 'anonymous comments must not share a block key'
	} else {
		assert err is ModelError && err.kind == .invalid_input
	}
}

fn test_list_follow_toggle_and_manual_anchor_with_filter_changes() {
	timeline := decode_comments('[{"position_ms":100,"text":"一","user_key":"fixture-1"},
		{"position_ms":200,"text":"二","user_key":"fixture-2"},
		{"position_ms":300,"text":"三","user_key":"fixture-3"}]')!
	mut player := new_player(timeline)
	assert player.following()
	assert player.seek(200).list_cursor? == 1
	player.set_follow(false)
	assert !player.following()
	assert player.seek(99).list_cursor? == 1
	assert player.frame().active.len == 0
	player.select_list_row(2)!
	player.set_user_blocked('fixture-1', true)!
	assert player.frame().list_cursor? == 1
	assert player.list_comment(1)?.text == '三'
	player.set_user_blocked('fixture-3', true)!
	assert player.frame().list_cursor == none
	player.set_follow(true)
	assert player.frame().list_cursor == none
	assert player.seek(300).list_cursor? == 0
	if _ := player.select_list_row(0) {
		assert false, 'manual cursor requires follow to be disabled'
	} else {
		assert err is ModelError && err.kind == .invalid_cursor
	}
	player.set_user_blocked('fixture-2', true)!
	assert player.list_count() == 0
	assert player.frame().active.len == 0
	assert player.frame().list_cursor == none
}

fn test_block_limit_rejects_additions_but_allows_removals() {
	mut player := new_player(Timeline{})
	for i in 0 .. max_blocked_users {
		player.set_user_blocked('fixture-${i}', true)!
	}
	player.set_user_blocked('fixture-0', true)!
	if _ := player.set_user_blocked('fixture-extra', true) {
		assert false
	} else {
		assert err is ModelError && err.kind == .limit_exceeded
	}
	player.set_user_blocked('fixture-0', false)!
	player.set_user_blocked('fixture-extra', true)!
}

fn filtered_player_count(timeline Timeline, key string) int {
	mut player := new_player(timeline)
	player.set_follow(false)
	player.set_user_blocked(key, true) or { panic('invalid synthetic key') }
	_ = player.seek(9999)
	return player.list_count()
}

fn test_players_share_only_immutable_timeline_between_threads() {
	timeline := decode_comments('[{"position_ms":0,"text":"一","user_key":"fixture-1"},
		{"position_ms":100,"text":"二","user_key":"fixture-1"},
		{"position_ms":200,"text":"三","user_key":"fixture-2"}]')!
	left := spawn filtered_player_count(timeline, 'fixture-1')
	right := spawn filtered_player_count(timeline, 'fixture-2')
	assert left.wait() == 1
	assert right.wait() == 2
	player := new_player(timeline)
	assert player.list_count() == 3
	assert player.following()
	assert player.frame().list_cursor? == 0
}

fn test_timeline_snapshot_compares_normalized_rows() {
	source := decode_comments('[{"position_ms":100,"text":"first","user_key":"a"},{"position_ms":200,"text":"second","user_key":"b"}]')!
	player := new_player(source)
	snapshot := player.timeline_snapshot()
	reordered := decode_comments('[{"position_ms":200,"text":"second","user_key":"b"},{"position_ms":100,"text":"first","user_key":"a"}]')!
	assert snapshot.same_rows(reordered)
	for changed in [
		'{"position_ms":200,"text":"changed","user_key":"b"}',
		'{"position_ms":200,"text":"second","user_key":"c"}',
		'{"position_ms":250,"text":"second","user_key":"b"}',
		'{"position_ms":200,"text":"second","user_key":"b","commands":["ue"]}',
	] {
		batch := decode_comments('[{"position_ms":100,"text":"first","user_key":"a"},' + changed + ']')!
		assert !snapshot.same_rows(batch)
	}
}
