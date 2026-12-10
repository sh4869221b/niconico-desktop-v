module main

import danmaku
import json2
import os
import time

// V 0.5.3's Windows os.Process creates a 64 KiB anonymous stdin pipe.
// An acknowledgement is required before sending the next smaller packet.
const gui_watch_packet = 32 * 1024
const gui_watch_message = 8 * 1024 * 1024

struct GuiWatchCommand {
	kind string
	generation u64
	video string
	title string
	quality string
	message string
	relay string
	resume ?ResumeStream
	comments []GuiWatchComment
}

struct GuiWatchComment {
	position_ms i64
	user_key string
	text string
	placement int
	size int
	rgb u32
}

fn gui_watch_comment_batch(timeline danmaku.Timeline) []GuiWatchComment {
	return timeline.copy_rows().map(GuiWatchComment{
		position_ms: it.position_ms
		user_key: it.user_key
		text: it.text
		placement: int(it.style.placement)
		size: int(it.style.size)
		rgb: it.style.rgb
	})
}

fn gui_watch_decode_comments(wire []GuiWatchComment) !danmaku.Timeline {
	if wire.len > danmaku.max_comments { return error('comment batch too large') }
	mut rows := []danmaku.Comment{cap: wire.len}
	for row in wire {
		if row.placement !in 0 .. 3 || row.size !in 0 .. 3 { return error('invalid comment style') }
		rows << danmaku.Comment{
			position_ms: row.position_ms
			user_key: row.user_key
			text: row.text
			style: danmaku.Style{
				placement: unsafe { danmaku.Placement(row.placement) }
				size: unsafe { danmaku.Size(row.size) }
				rgb: row.rgb
			}
		}
	}
	return danmaku.timeline_from_player_rows(rows)
}

struct GuiWatchReport {
	kind string
	generation u64
	resume ?ResumeStream
}

@[heap]
struct GuiWatchHost {
mut:
	process &os.Process = unsafe { nil }
	generation u64
	controls []GuiWatchCommand
	timeline ?GuiWatchCommand
	transmit string
	offset int
	expect_ack bool
	input string
	resume ?ResumeStream
	closing bool
}

fn (mut host GuiWatchHost) launch() bool {
	if host.process != unsafe { nil } {
		return !host.closing
	}
	mut process := os.new_process(os.executable())
	process.set_args(['--gui-watch-child'])
	process.set_redirect_stdio()
	process.run()
	if process.pid <= 0 { return false }
	host.process = process
	return true
}

fn (mut host GuiWatchHost) begin(video string, title string, quality string, message string) {
	host.generation++
	host.resume = none
	host.transmit = ''
	host.offset = 0
	host.timeline = none
	host.controls = [GuiWatchCommand{
		kind: 'prepare'
		generation: host.generation
		video: video
		title: title
		quality: quality
		message: message
	}]
}

fn (mut host GuiWatchHost) send(command GuiWatchCommand) {
	msg := GuiWatchCommand{ ...command, generation: host.generation }
	if msg.kind == 'comments' {
		host.timeline = msg
	} else {
		host.controls << msg
	}
}

fn (mut host GuiWatchHost) pump(mut view FoundationView) []GuiWatchReport {
	mut process := host.process
	if process == unsafe { nil } { return []GuiWatchReport{} }
	if !process.is_alive() {
		host.reap()
		return []GuiWatchReport{}
	}
	_ = process.stderr_read()
	host.input += read_gui_watch_report(process) or { '' }
	if host.input.len > 65_536 {
		host.stop()
		return []GuiWatchReport{}
	}
	mut reports := []GuiWatchReport{}
	for host.input.contains('\n') {
		line := host.input.all_before('\n').trim_right('\r')
		host.input = host.input.all_after('\n')
		if line == 'nico-packet-accepted' {
			view.log('gui-packet-accepted ${host.generation}')
			host.expect_ack = false
		} else if line.starts_with('nico-player ') {
			report := json2.decode[GuiWatchReport](line.all_after(' ')) or { continue }
			if report.generation == host.generation {
				if report.kind == 'status' {
					host.resume = report.resume
				} else if report.kind == 'quality' {
					reports << report
				}
			}
		}
	}
	if host.expect_ack { return reports }
	if host.offset >= host.transmit.len {
		host.transmit = ''
		host.offset = 0
		if host.controls.len != 0 {
			view.log('gui-send ${host.generation} ${host.controls[0].kind}')
			host.transmit = json2.encode(host.controls[0])
			host.controls.delete(0)
		} else if timeline := host.timeline {
			view.log('gui-send ${host.generation} comments')
			host.transmit = json2.encode(timeline)
			host.timeline = none
		}
	}
	if host.transmit.len > gui_watch_message {
		host.offset = host.transmit.len
	}
	if host.offset < host.transmit.len {
		end := if host.transmit.len - host.offset > gui_watch_packet {
			host.offset + gui_watch_packet
		} else {
			host.transmit.len
		}
		start := if host.offset == 0 { '1' } else { '0' }
		finish := if end == host.transmit.len { '1' } else { '0' }
		process.stdin_write(start + finish + host.transmit[host.offset..end] + '\n')
		host.offset = end
		host.expect_ack = true
	}
	return reports
}

fn (mut host GuiWatchHost) reap() {
	mut process := host.process
	if process == unsafe { nil } { return }
	process.wait()
	close_gui_watch_pipes(mut process)
	process.close()
	host.process = unsafe { nil }
	host.controls = []
	host.timeline = none
	host.transmit = ''
	host.offset = 0
	host.input = ''
	host.expect_ack = false
	host.resume = none
	host.closing = false
}

fn (mut host GuiWatchHost) stop() {
	mut process := host.process
	if process == unsafe { nil } { return }
	host.closing = true
	close_gui_watch_input(mut process)
	// EOF gives the child a chance to release its Media Engine before exiting.
	clock := time.new_stopwatch()
	for process.is_alive() && clock.elapsed() < 200 * time.millisecond {
		time.sleep(10 * time.millisecond)
	}
	if process.is_alive() { process.signal_kill() }
	host.reap()
}
