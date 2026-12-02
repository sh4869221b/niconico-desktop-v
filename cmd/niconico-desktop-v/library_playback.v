module main

import app
import ui

const watch_started_marker = 'niconico-watch-started '
const watch_skipped_marker = 'niconico-watch-skipped '

enum WatchOutcome {
	pending
	started
	skipped
}

struct WatchRequest {
	ticket u64
	video  app.Video
}

fn (mut view PlayerView) finish_watch(started bool) {
	if view.watch_ticket == 0 {
		return
	}
	marker := if started { watch_started_marker } else { watch_skipped_marker }
	println(marker + view.watch_ticket.str())
	flush_stdout()
	view.watch_ticket = 0
}

fn accept_watch_reply(previous string, chunk string, ticket u64) (string, WatchOutcome) {
	mut pending := previous + chunk
	started := watch_started_marker + ticket.str()
	skipped := watch_skipped_marker + ticket.str()
	mut outcome := WatchOutcome.pending
	for {
		end := pending.index('\n') or { break }
		if outcome == .pending {
			outcome = match pending[..end].trim_right('\r') {
				started { .started }
				skipped { .skipped }
				else { .pending }
			}
		}
		pending = pending[end + 1..]
	}
	// Discard an overlong partial diagnostic line. The IPC marker fits in 64 bytes.
	if pending.len > 64 {
		pending = ''
	}
	return pending, outcome
}

fn (mut controller PlayerController) watch_outcome(ticket u64) WatchOutcome {
	if controller.child == unsafe { nil } || controller.child.pid <= 0 {
		return .skipped
	}
	pending, outcome := accept_watch_reply(controller.watch_reply, controller.child.stdout_read(),
		ticket)
	controller.watch_reply = pending
	return outcome
}

fn (mut desktop Desktop) poll_watch_start() bool {
	request := desktop.watch_request or { return false }
	// A slow but valid decode still starts playback. The player settles the
	// ticket on completion or supersession, and exit ends an unfinished request.
	outcome := desktop.player.watch_outcome(request.ticket)
	if outcome != .pending || !desktop.player.is_open() {
		desktop.watch_request = none
	}
	if outcome == .started {
		desktop.record_selection(request.video)
		return true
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
			ticket: ticket
			video:  video
		}
	}
}

fn (mut desktop Desktop) refresh_watch_start(window &ui.Window) {
	if desktop.poll_watch_start() {
		desktop.refresh_details(window)
		desktop.refresh_library_controls(window)
	}
}
