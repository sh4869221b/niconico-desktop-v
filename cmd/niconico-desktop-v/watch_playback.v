module main

import app
import danmaku
import gg
import niconico
import os
import ui

struct ProviderWatchResult {
	source ?niconico.AuthorizedStream
	failure niconico.AccountFailure
	message string
}

struct ResumeStream {
	at f64
	paused bool
}

struct ManualCommentView {
	timeline danmaku.Timeline
	selection int
	offset_y int
}

@[heap]
struct WatchPlayback {
mut:
	view &FoundationView = &FoundationView{}
	panel &ui.SubWindow = unsafe { nil }
	job ?chan ProviderWatchResult
	comments_job ?chan danmaku.Timeline
	saved_comment_view ?ManualCommentView
	resume ?ResumeStream
	video string
	quality niconico.StreamQuality
	refreshed bool
	main_controls_logged bool
	last_list_probe string
	gui &GuiWatchHost = unsafe { nil }
}

fn (mut desktop Desktop) install_service_player(mut window ui.Window) {
	$if windows && amd64 {
		if desktop.fixture {
			return
		}
		mut player := desktop.watch_player
		player.view = &FoundationView{remote: true, factory: desktop.backend_factory}
		if desktop.gui_stream { player.gui = &GuiWatchHost{} }
		layout := ui.column(
			width: 790
			height: 530
			margin_: 12
			spacing: 8
			bg_color: gg.rgb(242, 246, 252)
			widths: ui.stretch
			heights: [40.0, 28.0, f64(ui.stretch), 38.0]
			children: [
				ui.row(widths: [f64(ui.stretch), 140.0, 100.0], heights: ui.stretch,
					spacing: 8, children: [
					ui.label(id: 'service-title', clipping: true, text_size: 20),
					action('service-quality', '配信画質 自動', desktop.next_service_quality),
					action('service-close', '閉じる', desktop.close_service_player),
				]),
				ui.label(id: 'mf-status', text: '配信準備中'),
				ui.row(widths: [f64(ui.stretch), 225.0], heights: ui.stretch, spacing: 8,
					children: [ui.canvas(id: 'mf-video'), player.view.comments.comment_panel(false)]),
				ui.row(widths: [150.0, 90.0, f64(ui.stretch)], heights: ui.stretch, spacing: 8,
					children: [
					ui.button(id: 'mf-play', text: '再生 / 一時停止', on_click: player.view.toggle),
					ui.button(id: 'mf-stop', text: '停止', on_click: player.view.stop),
					ui.slider(id: 'mf-seek', orientation: .horizontal, max: 1000,
						focus_on_thumb_only: false, on_value_changed: player.view.ruler),
				]),
			]
		)
		player.panel = ui.subwindow(id: 'service-player', x: 14, y: 48, layout: layout,
			drag: false, decoration: false)
		window.subwindows << player.panel
		$if watch_ui_probe ? {
			trace_path := os.getenv('NICO_WATCH_UI_TRACE')
			if trace_path != '' {
				player.view.trace = os.create(trace_path) or { panic(err) }
			}
		}
	}
}

fn (mut player WatchPlayback) reset(window &ui.Window) {
	player.job = none
	player.comments_job = none
	player.saved_comment_view = none
	player.resume = none
	if player.view.relay != unsafe { nil } {
		player.view.relay.stop()
		player.view.relay = unsafe { nil }
	}
	player.view.clear()
	player.view.stopped = false
	player.view.failure = ''
	if player.gui != unsafe { nil } { return }
	follow := player.video == '' || player.view.comments.model.following()
	player.view.comments.set_comment_timeline(window, danmaku.Timeline{}, follow)
}

fn (mut desktop Desktop) close_service_player(button &ui.Button) {
	desktop.drop_service_player(button.ui.window)
	desktop.update_redraw(button.ui.window)
}

fn (mut desktop Desktop) drop_service_player(window &ui.Window) {
	mut player := desktop.watch_player
	if !player.active() {
		return
	}
	if player.gui != unsafe { nil } { player.gui.stop() }
	player.view.comments.blocked = map[string]bool{}
	player.video = ''
	player.reset(window)
	player.view.label = ''
	mut title := window.get_or_panic[ui.Label]('service-title')
	title.set_text('')
	player.panel.set_visible(false)
}

fn (mut desktop Desktop) next_service_quality(button &ui.Button) {
	desktop.change_service_quality(button.ui.window, desktop.watch_player.position())
}

fn (mut desktop Desktop) change_service_quality(window &ui.Window, resume ?ResumeStream) {
	mut player := desktop.watch_player
	if player.video == '' || player.job != none {
		return
	}
	player.quality = match player.quality {
		.auto { .economy }
		.economy { .high }
		.high { .auto }
	}
	mut label := window.get_or_panic[ui.Button]('service-quality')
	label.set_text(match player.quality {
		.auto { '配信画質 自動' }
		.economy { '配信画質 軽量' }
		.high { '配信画質 高画質' }
	})
	desktop.start_service_stream(window, player.video, resume, false)
}

fn (player &WatchPlayback) position() ?ResumeStream {
	if player.gui != unsafe { nil } { return player.gui.resume }
	if session := player.view.session {
		state := session.status()
		if state.ready && !state.ended {
			return ResumeStream{at: state.position, paused: state.paused}
		}
	}
	return none
}

fn (player &WatchPlayback) manual_comment_view(window &ui.Window, video string) ?ManualCommentView {
	model := player.view.comments.model
	if video != player.video || model.following() {
		return none
	}
	// A second stream change can arrive while the refreshed comments are pending.
	if model.list_count() == 0 {
		return player.saved_comment_view
	}
	list := window.get_or_panic[ui.ListBox]('player-comments')
	return ManualCommentView{
		timeline: model.timeline_snapshot()
		selection: list.selection
		offset_y: list.scrollview.offset_y
	}
}

fn (mut player WatchPlayback) apply_service_comments(window &ui.Window, timeline danmaku.Timeline) {
	follow := player.view.comments.model.following()
	player.view.comments.set_comment_timeline(window, timeline, follow)
	if saved := player.saved_comment_view {
		if !follow && saved.timeline.same_rows(timeline) {
			mut view := &player.view.comments
			mut list := window.get_or_panic[ui.ListBox]('player-comments')
			if comment := view.model.list_comment(saved.selection) {
				view.model.select_list_row(saved.selection) or {}
				list.selection = saved.selection
				view.target = comment.user_key
			}
			view.set_comment_scroll(mut list, saved.offset_y)
		}
	}
	player.saved_comment_view = none
}

fn (mut desktop Desktop) start_service_stream(window &ui.Window, video string, resume ?ResumeStream,
	refresh bool) {
	mut player := desktop.watch_player
	if player.panel == unsafe { nil } {
		return
	}
	saved := if player.gui == unsafe { nil } { player.manual_comment_view(window, video) } else { none }
	player.reset(window)
	player.video = video
	player.resume = resume
	player.saved_comment_view = saved
	player.refreshed = refresh
	player.view.notice = if refresh { '配信許可を更新しています' } else { '視聴許可を確認しています' }
	selected_title := display_line((desktop.session.selected_video() or { app.Video{} }).title, 40)
	if player.gui != unsafe { nil } {
		was_open := player.gui.process != unsafe { nil }
		if !player.gui.launch() {
			desktop.player_error = true
			desktop.refresh_details(window)
			return
		}
		if !was_open { player.view.log('gui-child ${player.gui.process.pid}') }
		player.gui.begin(video, selected_title, '${player.quality}', player.view.notice)
	} else {
		mut title := window.get_or_panic[ui.Label]('service-title')
		title.set_text(selected_title)
		if player.view.texture == 0 { player.view.init(window) }
		player.panel.set_visible(true)
	}
	player.view.factory.accepts(.authorized_relay) or {
		player.view.failure = err.msg()
		if player.gui != unsafe { nil } { player.gui.send(GuiWatchCommand{kind: 'failure', message: err.msg()}) }
		$if watch_ui_probe ? {
			player.view.log('service-backend-unavailable')
		}
		player.video = ''
		player.saved_comment_view = none
		desktop.update_redraw(window)
		return
	}
	job := chan ProviderWatchResult{cap: 1}
	player.job = job
	spawn request_service_stream(desktop.watch_client, video, desktop.account_cookie, player.quality, job)
	desktop.update_redraw(window)
}

fn request_service_stream(client niconico.WatchClient, video string, cookie string,
	quality niconico.StreamQuality, job chan ProviderWatchResult) {
	source := client.authorize(video, cookie, quality) or {
		job <- ProviderWatchResult{
			failure: if err is niconico.WatchError { err.reason } else { .transport }
			message: if err is niconico.WatchError { err.msg() } else { '配信許可を確認できませんでした。' }
		}
		return
	}
	job <- ProviderWatchResult{source: source}
}

fn request_service_comments(client niconico.WatchClient, source niconico.AuthorizedStream,
	job chan danmaku.Timeline) {
	timeline := client.stream_comments(source) or { danmaku.Timeline{} }
	job <- timeline
}

fn (mut desktop Desktop) poll_service_player(window &ui.Window) {
	mut player := desktop.watch_player
	if !player.active() {
		return
	}
	if player.gui != unsafe { nil } {
		reports := player.gui.pump(mut player.view)
		if player.gui.process == unsafe { nil } {
			player.video = ''
			player.reset(window)
			player.view.log('gui-child-closed ${player.gui.generation} ${player.gui.exit_code}')
			return
		}
		for report in reports {
			if report.generation == player.gui.generation {
				desktop.change_service_quality(window, report.resume)
			}
		}
	}
	if job := player.job {
		select {
			result := <-job {
				player.job = none
				if source := result.source {
					desktop.open_service_source(window, source)
				} else {
					player.saved_comment_view = none
					player.view.failure = result.message
					if player.gui != unsafe { nil } {
						player.gui.send(GuiWatchCommand{kind: 'failure', message: result.message})
					}
					if niconico.account_action(.initial_playback, result.failure, desktop.account.status)
						== .clear_and_offer_signin {
						desktop.expire_account(window)
					}
				}
			}
			else {}
		}
	}
	if job := player.comments_job {
		select {
			timeline := <-job {
				player.comments_job = none
				if player.gui != unsafe { nil } {
					player.gui.send(GuiWatchCommand{kind: 'comments', comments: gui_watch_comment_batch(timeline)})
				} else {
					player.apply_service_comments(window, timeline)
				}
				if player.view.trace != none {
					player.view.log('service-comments ${timeline.len()}')
				}
			}
			else {}
		}
	}
	if player.view.relay != unsafe { nil }
		&& player.view.relay.failure() == .stream_url_expired && !player.refreshed {
		desktop.start_service_stream(window, player.video, player.position(), true)
	}
	if player.gui != unsafe { nil } { return }
	if resume := player.resume {
		if mut session := player.view.session {
			state := session.status()
			if state.ready && state.duration > 0 && !state.seeking {
				player.resume = none
				if resume.paused {
					session.pause() or { player.view.failure = err.msg() }
				}
				if resume.at > 0 && resume.at < state.duration {
					player.view.seek_to = resume.at
				}
			}
		}
	}
	player.view.draw(window)
}

fn (mut desktop Desktop) open_service_source(window &ui.Window, source niconico.AuthorizedStream) {
	mut player := desktop.watch_player
	player.view.relay = desktop.watch_client.relay(source) or {
		player.saved_comment_view = none
		player.view.failure = '配信のローカル中継を開始できませんでした。'
		if player.gui != unsafe { nil } {
			player.gui.send(GuiWatchCommand{kind: 'failure', message: player.view.failure})
		}
		return
	}
	if player.gui != unsafe { nil } {
		player.gui.send(GuiWatchCommand{
			kind: 'open'
			title: display_line(source.title, 40)
			relay: player.view.relay.url
			resume: player.resume
		})
		player.resume = none
		player.view.log('service-open ${player.quality}')
		job := chan danmaku.Timeline{cap: 1}
		player.comments_job = job
		spawn request_service_comments(desktop.watch_client, source, job)
		return
	}
	mut title := window.get_or_panic[ui.Label]('service-title')
	title.set_text(display_line(source.title, 40))
	player.view.open_relay()
	if player.view.session != none {
		player.view.log('service-open ${player.quality}')
		job := chan danmaku.Timeline{cap: 1}
		player.comments_job = job
		spawn request_service_comments(desktop.watch_client, source, job)
	} else {
		player.saved_comment_view = none
	}
}

fn service_player_supported() bool {
	$if windows && amd64 {
		return true
	} $else {
		return false
	}
}

fn (player &WatchPlayback) active() bool {
	if player.gui != unsafe { nil } { return player.gui.process != unsafe { nil } }
	return player.panel != unsafe { nil } && player.panel.is_visible()
}

fn (mut desktop Desktop) close_service_resources(_ &ui.Window) {
	mut player := desktop.watch_player
	if player.gui != unsafe { nil } { player.gui.stop() }
	if player.view.relay != unsafe { nil } {
		player.view.relay.stop()
		player.view.relay = unsafe { nil }
	}
	player.view.clear()
	if mut trace := player.view.trace {
		trace.close()
	}
}


fn (mut desktop Desktop) log_watch_probe_controls(window &ui.Window) {
	$if watch_ui_probe ? {
		mut player := desktop.watch_player
		if player.view.trace == none {
			return
		}
		if !player.main_controls_logged {
			query := window.get_or_panic[ui.TextBox]('query')
			search := window.get_or_panic[ui.Button]('keyword')
			results := window.get_or_panic[ui.ListBox]('videos')
			play := window.get_or_panic[ui.Button]('player')
			if results.width > 0 && play.width > 0 && query.width > 0 {
				player.view.log('service-search ${query.x + query.width / 2} ${query.y + query.height / 2} ${search.x + search.width / 2} ${search.y + search.height / 2} ${results.x + 75} ${results.y + 20} ${play.x + play.width / 2} ${play.y + play.height / 2} ${window.get_ui().gg.scale}')
				player.main_controls_logged = true
			}
		}
		if player.gui != unsafe { nil } { return }
		if player.active() && !player.view.controls_logged {
			play := window.get_or_panic[ui.Button]('mf-play')
			quality := window.get_or_panic[ui.Button]('service-quality')
			seek := window.get_or_panic[ui.Slider]('mf-seek')
			image := window.get_or_panic[ui.Canvas]('mf-video')
			if play.width > 0 && seek.width > 0 && image.width > 0 {
				player.view.log('service-controls ${play.x + play.width / 2} ${play.y + play.height / 2} ${quality.x + quality.width / 2} ${quality.y + quality.height / 2} ${seek.x} ${seek.y + seek.height / 2} ${seek.width} ${image.x + image.width / 2} ${image.y + image.height / 2}')
				follow := window.get_or_panic[ui.Button]('comments-follow')
				list := window.get_or_panic[ui.ListBox]('player-comments')
				x, y := list.scrollview.orig_xy()
				player.view.log('service-comment-controls ${follow.x + follow.width / 2} ${follow.y + follow.height / 2} ${x + 40} ${y + 12}')
				heading := window.get_or_panic[ui.Label]('comments-heading')
				player.view.log('service-comment-title ${heading.text}')
				player.view.controls_logged = true
			}
		}
		if player.active() && player.view.comments.model.list_count() > 0 {
			comments := player.view.comments
			list := window.get_or_panic[ui.ListBox]('player-comments')
			scroll := list.scrollview
			row := comments.frame.list_cursor or { -1 }
			follow := window.get_or_panic[ui.Button]('comments-follow')
			viewport := scroll.height - if scroll.active_x { ui.scrollbar_size } else { 0 }
			state := '${int(comments.model.following())} ${row} ${list.selection} ${scroll.offset_y} ${viewport} ${list.item_height} ${int(scroll.active_y)} ${int(follow.text == "追従 ON")} ${int(follow.text == "再生位置に追従")}'
			if state != player.last_list_probe {
				player.view.log('service-list ${state}')
				player.last_list_probe = state
			}
		}
	}
}
