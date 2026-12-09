module main

struct LocalVodFrameTrace {
mut:
	frames []LocalVodFrameRow
	take_at u64
	take_cursor i64
	previous_take_at u64
	previous_take_cursor i64
	present_id int
}

struct LocalVodFrameRow {
mut:
	pts i64
	deadline i64
	queued_at u64
	queued_cursor i64
	take_at u64
	take_cursor i64
	previous_take_at u64
	previous_take_cursor i64
	expired bool
	upload_begin u64
	upload_end u64
	canvas_at u64
	present_begin u64
	present_end u64
	present_status int
}

fn local_vod_frame_id(at i64, end i64, origin i64) int {
	return int((at - origin) / (end - at)) + 1
}
