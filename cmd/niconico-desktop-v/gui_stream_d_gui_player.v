module main

import danmaku
import gui
import json2
import os
import playback
import sokol.sapp
import strings

struct GuiCommentViewport {
	timeline danmaku.Timeline
	row int
	scroll f32
}

struct GuiWatchChild {
	read_pipe voidptr
	write_pipe voidptr
mut:
	generation u64
	video string
	title string
	quality string
	relay string
	ffmpeg bool
	ffmpeg_path string
	input string
	message strings.Builder = strings.new_builder(4096)
	in_message bool
	resume ?ResumeStream
	last_report u64
	requesting bool
	saved ?GuiCommentViewport
	restore_scroll ?f32
}

fn run_gui_watch(font string, input_arg string, output_arg string) ! {
	read_pipe := gui_watch_child_pipe(input_arg)!
	defer { close_gui_watch_pipe(read_pipe) }
	write_pipe := gui_watch_child_pipe(output_arg)!
	if write_pipe == read_pipe { return error('invalid player pipes') }
	defer { close_gui_watch_pipe(write_pipe) }
	mut view := &GuiFoundation{
		font: font
		player: &FoundationView{remote: true, notice: '視聴許可を確認しています'}
		watch: &GuiWatchChild{read_pipe: read_pipe, write_pipe: write_pipe}
	}
	$if mf_ui_probe ? {
		run_gui_foundation_window(mut view, 'NICO_GUI_WATCH_TRACE')
	} $else {
		run_gui_foundation_window(mut view, '')
	}
}

fn (mut child GuiWatchChild) read_command() !GuiWatchCommand {
	mut block := []u8{len: 4096}
	for _ in 0 .. 9 {
		count := read_gui_watch_pipe(child.read_pipe, mut block)!
		if count == 0 { break }
		child.input += block[..count].bytestr()
		if child.input.len > gui_watch_packet + 3 {
			return error('invalid player packet')
		}
		if child.input.ends_with('\n') {
			if child.input.len < 3 || child.input[0] !in [`0`, `1`] || child.input[1] !in [`0`, `1`] {
				return error('invalid player packet')
			}
			complete := child.input[1] == `1`
			if child.input[0] == `1` {
				child.message = strings.new_builder(4096)
				child.in_message = true
			}
			payload := child.input[2..child.input.len - 1]
			if !child.in_message || payload.len > gui_watch_message - child.message.len {
				return error('invalid player message')
			}
			child.message.write_string(payload)
			child.input = ''
			write_error := write_gui_watch_report(child.write_pipe, 'nico-packet-accepted')
			if write_error != 0 { return error_with_code('player acknowledgement failed', int(write_error)) }
			if complete {
				child.in_message = false
				data := child.message.str()
				child.message = strings.new_builder(4096)
				return json2.decode[GuiWatchCommand](data)!
			}
			break
		}
	}
	return GuiWatchCommand{}
}

fn gui_apply_watch_commands(mut view GuiFoundation, mut window gui.Window) {
	mut child := view.watch
	cmd := child.read_command() or {
		view.player.log('service-pipe-closed ${err.code()}')
		view.player.clear()
		sapp.quit()
		return
	}
	if cmd.kind != '' {
		view.player.log('service-command ${cmd.generation} ${cmd.kind}')
		if cmd.kind == 'prepare' && cmd.generation > child.generation {
			gui_prepare_watch(mut view, mut window, cmd)
		} else if cmd.generation == child.generation && child.generation != 0 {
			match cmd.kind {
				'open' {
					child.relay = cmd.relay
					child.ffmpeg = cmd.ffmpeg
					child.ffmpeg_path = cmd.ffmpeg_path
					child.title = cmd.title
					child.resume = cmd.resume
					gui_open_watch_session(mut view)
				}
				'comments' {
					timeline := gui_watch_decode_comments(cmd.comments) or { return }
					gui_install_watch_comments(mut view, timeline)
					view.player.log('service-comments ${timeline.len()}')
				}
				'failure' {
					view.player.clear()
					view.player.failure = cmd.message
					child.requesting = false
					view.player.log('service-watch-failure ${child.generation}')
				}
				else {}
			}
		}
		window.update_window()
	}
}

fn gui_prepare_watch(mut view GuiFoundation, mut window gui.Window, command GuiWatchCommand) {
	mut child := view.watch
	mut comments := &view.player.comments
	same := child.video == command.video
	follow := !same || comments.model.following()
	if same && !follow && comments.model.list_count() > 0 {
		child.saved = GuiCommentViewport{
			timeline: comments.model.timeline_snapshot()
			row: comments.frame.list_cursor or { -1 }
			scroll: window.scroll_vertical_pct(gui_comment_scroll)
		}
	} else if follow {
		child.saved = none
	}
	if !same {
		comments.blocked = map[string]bool{}
	}
	child.restore_scroll = none
	view.comment_scroll_target = none
	view.comment_scroll_pending = true
	view.comment_scroll = 0
	window.scroll_vertical_to(gui_comment_scroll, 0)
	gui_set_comment_timeline(mut comments, danmaku.Timeline{}, follow)
	view.comment_rows = []gui.ListBoxOption{}
	view.player.clear()
	view.player.stopped = false
	view.player.failure = ''
	view.player.notice = command.message
	view.status = playback.Status{}
	view.seek_drag = false
	child.generation = command.generation
	child.video = command.video
	child.title = command.title
	child.quality = command.quality
	child.relay = ''
	child.ffmpeg = false
	child.ffmpeg_path = ''
	child.resume = none
	child.requesting = false
	view.player.log('service-generation ${child.generation} ${child.quality} ${int(same)} ${int(follow)}')
}

fn gui_set_comment_timeline(mut comments PlayerComments, timeline danmaku.Timeline, follow bool) {
	comments.model = danmaku.new_player(timeline)
	comments.model.set_follow(follow)
	for key, _ in comments.blocked {
		comments.model.set_user_blocked(key, true) or { continue }
	}
	comments.frame = comments.model.frame()
	comments.position_ms = 0
	comments.target = ''
}

fn gui_install_watch_comments(mut view GuiFoundation, timeline danmaku.Timeline) {
	mut child := view.watch
	mut comments := &view.player.comments
	follow := comments.model.following()
	gui_set_comment_timeline(mut comments, timeline, follow)
	view.comment_rows = []gui.ListBoxOption{}
	if saved := child.saved {
		if !follow && saved.timeline.same_rows(timeline) {
			if row := comments.model.list_comment(saved.row) {
				comments.model.select_list_row(saved.row) or {}
				comments.target = row.user_key
				comments.frame = comments.model.frame()
			}
			child.restore_scroll = saved.scroll
		}
	}
	child.saved = none
}

fn gui_open_watch_session(mut view GuiFoundation) {
	mut player := view.player
	player.clear()
	player.stopped = false
	player.failure = ''
	player.notice = '配信準備中'
	view.status = playback.Status{}
	$if windows && amd64 {
		mut session := gui_make_watch_session(view.watch) or {
			player.failure = err.msg()
			return
		}
		session.set_volume(gui_effective_volume(view)) or { player.failure = err.msg() }
		player.session = session
		if view.watch.ffmpeg { view.watch.resume = none }
		player.log(if session.status().gpu_probe_requested {
			'service-backend ffmpeg d3d11va waveout'
		} else if view.watch.ffmpeg { 'service-backend ffmpeg software waveout' } else { 'service-backend media-foundation' })
		player.log('service-open ${view.watch.quality}')
		player.log('service-volume ${gui_effective_volume(view):.2f}')
	}
}

fn gui_restore_watch_position(mut view GuiFoundation, mut session playback.Session) {
	mut child := view.watch
	if resume := child.resume {
		state := session.status()
		if state.ready && state.duration > 0 && !state.seeking && !state.seek_pending {
			child.resume = none
			if resume.paused {
				session.pause() or { view.player.failure = err.msg() }
			}
			if resume.at > 0 && resume.at < state.duration {
				view.player.seek_to = resume.at
			}
		}
	}
}

fn gui_watch_position(view &GuiFoundation) ?ResumeStream {
	state := view.status
	if state.ready && !state.ended {
		return ResumeStream{at: state.position, paused: state.paused}
	}
	return none
}

fn gui_report_watch(view &GuiFoundation, kind string) {
	report := GuiWatchReport{kind: kind, generation: view.watch.generation, resume: gui_watch_position(view)}
	_ = write_gui_watch_report(view.watch.write_pipe, 'nico-player ' + json2.encode(report))
}

fn gui_request_watch_quality(_ &gui.Layout, mut _ gui.Event, mut window gui.Window) {
	mut view := window.state[GuiFoundation]()
	if view.watch.relay != '' && !view.watch.requesting {
		view.watch.requesting = true
		gui_report_watch(view, 'quality')
	}
}

fn gui_close_watch(_ &gui.Layout, mut _ gui.Event, mut window gui.Window) {
	mut view := window.state[GuiFoundation]()
	view.player.clear()
	sapp.quit()
}

fn gui_make_watch_session(watch &GuiWatchChild) !playback.Session {
	$if windows && amd64 {
		if watch.ffmpeg {
			resume := watch.resume or { ResumeStream{} }
			$if watch_ui_probe && mf_ui_probe ? {
				if watch.video == gui_hd_fixture_video && os.getenv('NICO_GUI_HD_AUTOPLAY') == '1'
					&& os.is_abs_path(os.getenv('NICONICO_FIXTURE_LIBRARY_DIR'))
					&& os.getenv('NICO_GUI_HD_GPU') != '' {
					choice := playback.ffmpeg_gpu_probe(os.getenv('NICO_GUI_HD_GPU'),
						os.getenv('NICO_GUI_HD_PCI'))!
					return playback.open_ffmpeg_gpu_probe_relay(watch.relay, watch.ffmpeg_path,
						resume.at, resume.paused, choice)
				}
			}
			return playback.open_ffmpeg_player_relay(watch.relay, watch.ffmpeg_path, resume.at, resume.paused)
		}
		return playback.open_player_relay(watch.relay)
	} $else {
		return error('Windows x64 が必要です。')
	}
}
