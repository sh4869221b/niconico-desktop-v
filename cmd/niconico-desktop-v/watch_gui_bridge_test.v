module main

import danmaku
import json2
import niconico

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

fn test_comment_report_round_trip_and_fixed_labels() {
	for report in [
		niconico.CommentReport{ state: .ready },
		niconico.CommentReport{ state: .empty, targets: 2, threads: 1 },
		niconico.CommentReport{ state: .filtered, targets: -1, threads: 1 },
		niconico.CommentReport{ state: .partial },
		niconico.CommentReport{ state: .limited },
		niconico.CommentReport{ state: .missing_feed },
		niconico.CommentReport{ state: .transport },
		niconico.CommentReport{ state: .http_status, status: 403 },
		niconico.CommentReport{ state: .api_status, status: 429 },
		niconico.CommentReport{ state: .invalid_page },
		niconico.CommentReport{ state: .response_limit },
	] {
		packet := GuiWatchCommand{ kind: 'comments', generation: 3, comment_report: report }
		wire := json2.encode(packet)
		got := json2.decode[GuiWatchCommand](wire)!
		assert got.comment_report == report
		assert got.generation == 3 && got.comments.len == 0
		assert !wire.contains('threadKey') && !wire.contains('https://')
		heading := comment_heading(got.comment_report, 'コメント一覧')
		match report.state {
			.ready {
				assert heading == 'コメント一覧'
			}
			.empty {
				assert heading == 'コメント 0件 C01 2/1'
			}
			.http_status {
				assert heading == 'コメント取得失敗 C22/403'
			}
			.api_status {
				assert heading == 'コメント取得失敗 C23/429'
			}
			else {
				assert heading.contains('C')
			}
		}
	}
}

fn test_pending_comment_report_is_discarded_on_video_change() {
	mut host := GuiWatchHost{}
	host.begin('sm987650001', 'First', 'auto', '')
	host.send(GuiWatchCommand{ kind: 'comments', comment_report: niconico.CommentReport{ state: .invalid_page } })
	assert host.timeline != none
	host.begin('sm987650002', 'Next', 'auto', '')
	assert host.timeline == none && host.generation == 2
	assert host.controls.len == 1 && host.controls[0].generation == 2
}
