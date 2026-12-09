module main

import time

__global (
	local_vod_present_trace &LocalVodFrameTrace = unsafe { nil }
)

@[export: 'nico_probe_present']
fn local_vod_present(returned int, status int) {
	mut trace := local_vod_present_trace
	if trace == unsafe { nil } || trace.present_id == 0 {
		return
	}
	mut row := &trace.frames[trace.present_id]
	if returned == 0 {
		row.present_begin = time.sys_mono_now()
	} else {
		row.present_end = time.sys_mono_now()
		row.present_status = status
		trace.present_id = 0
	}
}

fn (mut trace LocalVodFrameTrace) before_take(position i64) {
	trace.previous_take_at = trace.take_at
	trace.previous_take_cursor = trace.take_cursor
	trace.take_at = time.sys_mono_now()
	trace.take_cursor = position
}

fn (mut trace LocalVodFrameTrace) pop(id int, expired bool) {
	if id <= 0 || id >= trace.frames.len {
		return
	}
	mut row := &trace.frames[id]
	row.take_at = trace.take_at
	row.take_cursor = trace.take_cursor
	row.previous_take_at = trace.previous_take_at
	row.previous_take_cursor = trace.previous_take_cursor
	row.expired = expired
}

fn (mut probe LocalVodUiProbe) dump_frame_trace() {
	for id in 1 .. probe.frame_trace.frames.len {
		row := probe.frame_trace.frames[id]
		if row.queued_at != 0 {
			probe.log('frame_chain ${id} ${row.pts} ${row.deadline} ${row.queued_at} ${row.queued_cursor} ${row.take_at} ${row.take_cursor} ${row.previous_take_at} ${row.previous_take_cursor} ${int(row.expired)} ${row.upload_begin} ${row.upload_end} ${row.canvas_at} ${row.present_begin} ${row.present_end} ${row.present_status}')
		}
	}
}
