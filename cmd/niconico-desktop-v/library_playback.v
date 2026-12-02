module main

import app
import time
import ui

const watch_started_marker = 'niconico-watch-started '
const watch_start_timeout = u64(9 * time.second)

struct WatchRequest {
	ticket   u64
	video    app.Video
	deadline u64
}

fn announce_watch_start(ticket u64) {
	if ticket != 0 {
		println(watch_started_marker + ticket.str())
		flush_stdout()
	}
}

fn accept_watch_reply(previous string, chunk string, ticket u64) (string, bool) {
	mut pending := previous + chunk
	expected := watch_started_marker + ticket.str()
	mut accepted := false
	for {
		end := pending.index('\n') or { break }
		if pending[..end].trim_right('\r') == expected {
			accepted = true
		}
		pending = pending[end + 1..]
	}
	// Discard an overlong partial diagnostic line. The IPC marker fits in 64 bytes.
	if pending.len > 64 {
		pending = ''
	}
	return pending, accepted
}

fn (mut controller PlayerController) watch_started(ticket u64) bool {
	if controller.child == unsafe { nil } || controller.child.pid <= 0 {
		return false
	}
	pending, accepted := accept_watch_reply(controller.watch_reply, controller.child.stdout_read(),
		ticket)
	controller.watch_reply = pending
	return accepted
}

fn (mut desktop Desktop) poll_watch_start() bool {
	request := desktop.watch_request or { return false }
	if desktop.player.watch_started(request.ticket) {
		desktop.watch_request = none
		desktop.record_selection(request.video)
		return true
	}
	if time.sys_mono_now() >= request.deadline || !desktop.player.is_open() {
		desktop.watch_request = none
	}
	return false
}

fn (mut desktop Desktop) watch_ticket(video app.Video, explicit bool) u64 {
	if explicit && desktop.fixture && desktop.library.store != none
		&& video.id in ['demo-001', 'demo-005', 'demo-006'] {
		desktop.next_watch_ticket++
		return desktop.next_watch_ticket
	}
	return 0
}

fn (mut desktop Desktop) request_watch_start(ticket u64, video app.Video) {
	if ticket != 0 {
		desktop.watch_request = WatchRequest{
			ticket:   ticket
			video:    video
			deadline: time.sys_mono_now() + watch_start_timeout
		}
	}
}

fn (mut desktop Desktop) refresh_watch_start(window &ui.Window) {
	if desktop.poll_watch_start() {
		desktop.refresh_details(window)
		desktop.refresh_library_controls(window)
	}
}
