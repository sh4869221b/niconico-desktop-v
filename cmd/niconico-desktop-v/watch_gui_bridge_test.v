module main

import danmaku
import json2

fn test_player_command_round_trip_preserves_session_position_and_comment_styles() {
	rows := [danmaku.Comment{position_ms: 123, text: '日本語\nコメント', user_key: 'synthetic',
		style: danmaku.Style{placement: .top, size: .small, rgb: 0xffcc00}}]
	source := danmaku.timeline_from_player_rows(rows) or { panic(err) }
	packet := GuiWatchCommand{
		kind: 'comments'
		generation: 4
		resume: ResumeStream{at: 4.25, paused: true}
		comments: gui_watch_comment_batch(source)
	}
	wire := json2.encode(packet)
	assert !wire.contains('\n')
	read := json2.decode[GuiWatchCommand](wire) or { panic(err) }
	assert read.kind == packet.kind
	assert read.generation == 4
	resume := read.resume or { panic('missing playback position') }
	assert resume == ResumeStream{at: 4.25, paused: true}
	timeline := gui_watch_decode_comments(read.comments) or { panic(err) }
	assert timeline.same_rows(source)
}
