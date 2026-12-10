module main

import danmaku
import gg
import gui
import os
import playback
import sokol.sapp

const gui_comment_scroll = u32(210)

@[heap]
struct GuiFoundation {
	font string
mut:
	player          &FoundationView
	path            string
	status          playback.Status
	preview         bool
	seek_drag       bool
	observed_update bool
	observed_layout bool
	watch           &GuiWatchChild = unsafe { nil }
	volume          f64 = 0.75
	comment_scroll  f32
	comment_scroll_pending bool
	comment_scroll_target ?f32
	comment_probe string
	comment_rows []gui.ListBoxOption
}

fn run_gui_foundation(font string, path string, factory playback.Factory, preview bool) {
	mut player := &FoundationView{ start_path: path, factory: factory }
	mut view := &GuiFoundation{ font: font, player: player, path: path, preview: preview }
	$if mf_ui_probe ? {
		run_gui_foundation_window(mut view, 'NICO_MF_TEST_TRACE')
	} $else {
		run_gui_foundation_window(mut view, '')
	}
}

fn run_gui_foundation_window(mut view GuiFoundation, trace_env string) {
	mut player := view.player
	$if mf_ui_probe ? {
		trace_path := os.getenv(trace_env)
		if trace_path != '' {
			player.trace = os.create(trace_path) or { panic(err) }
		}
	}
	mut window := gui.window(
		title:        if view.watch != unsafe { nil } { 'Niconico Desktop V • 配信プレイヤー' } else { 'Niconico Desktop V • Media Foundation' }
		width:        980
		height:       630
		state:        view
		dragndrop:    false
		cursor_blink: true
		on_init:      gui_foundation_init
		on_event:     gui_foundation_event
	)
	window.set_theme(gui.theme_light_bordered)
	window.run()
	player.clear()
	if mut trace := player.trace {
		trace.close()
	}
}

fn gui_foundation_init(mut window gui.Window) {
	mut view := window.state[GuiFoundation]()
	window.add_font_file(view.font) or {
		eprintln('日本語フォントを読み込めません: ${err.msg()}')
		sapp.quit()
		return
	}
	view.player.log('mf-cjk ${window.resolve_font_name('Noto Sans CJK JP')}')
	mut context := window.context()
	view.player.texture = context.new_streaming_image(playback.preview_width,
		playback.preview_height, 4,
		min_filter: .nearest
		mag_filter: .nearest
	)
	view.player.log('mf-gui-texture-ready')
	// gg calls update before the GUI rebuilds and submits renderers, on the window
	// thread that owns both the Media Foundation session and the texture.
	context.config = gg.Config{ ...context.config, update_fn: gui_foundation_update }
	context.ui_mode = false
	view.player.log('mf-gui-frame-hook-ready')
	if view.watch == unsafe { nil } && (view.player.trace != none || view.preview) {
		view.player.comments.model = danmaku.new_player(synthetic_comments() or { danmaku.Timeline{} })
		view.player.comments.model.set_follow(true)
	}
	if view.preview {
		for y in 0 .. playback.preview_height {
			for x in 0 .. playback.preview_width {
				index := (y * playback.preview_width + x) * 4
				view.player.rgba[index] = u8(x * 255 / playback.preview_width)
				view.player.rgba[index + 1] = u8(y * 255 / playback.preview_height)
				view.player.rgba[index + 2] = 180
				view.player.rgba[index + 3] = 255
			}
		}
		context.update_pixel_data(view.player.texture, view.player.rgba.data)
		view.player.image = true
		view.status = playback.Status{ width: 640, height: 360 }
		gui_comment_tick(mut view.player.comments, 260)
		view.player.label = '合成テクスチャ • 日本語コメント'
	} else if view.path != '' {
		view.player.open(view.path)
	}
	window.update_view(gui_foundation_layout)
	view.player.log('mf-gui-initialized')
}

fn gui_japanese(text string, size f32, color gui.Color) gui.View {
	return gui.text(
		text:       text
		text_style: gui.TextStyle{ family: 'Noto Sans CJK JP', size: size, color: color }
	)
}

fn gui_mf_button(id string, focus u32, text string, handler fn (&gui.Layout, mut gui.Event, mut gui.Window)) gui.View {
	return gui.button(
		id:       id
		id_focus: focus
		height:   38
		on_click: handler
		content:  [gui_japanese(text, 16, gui.theme().text_style.color)]
	)
}

fn gui_foundation_layout(window &gui.Window) gui.View {
	w, h := window.window_size()
	mut view := window.state[GuiFoundation]()
	if !view.observed_layout {
		view.observed_layout = true
		view.player.log('mf-gui-first-layout')
	}
	video_width := if w > 600 { w - 292 } else { 308 }
	video_height := if h > 230 { h - 162 } else { 100 }
	toolbar := if view.watch != unsafe { nil } {
		gui_watch_heading(view)
	} else {
		gui_foundation_path(view)
	}
	mut list_window := unsafe { &gui.Window(window) }
	return gui.column(
		width:   w
		height:  h
		sizing:  gui.fixed_fixed
		spacing: 8
		padding: gui.Padding{16, 16, 16, 16}
		content: [
			toolbar,
			gui_japanese(view.player.label, 16, gui.theme().text_style.color),
			gui.row(
				sizing:  gui.fill_fit
				spacing: 8
				padding: gui.padding_none
				content: [
					gui_video_view(view, video_width, video_height),
					gui_foundation_comments(mut view, video_height, mut list_window),
				]
			),
			gui.row(
				sizing:  gui.fill_fixed
				height:  38
				spacing: 8
				padding: gui.padding_none
				content: [
					gui_mf_button('mf-play', 203, '再生 / 一時停止', gui_foundation_toggle),
					gui_mf_button('mf-stop', 204, '停止', gui_foundation_stop),
					gui.range_slider(
						id:        'mf-seek'
						id_focus:  205
						sizing:    gui.fill_fit
						height:    38
						min:       0
						max:       1000
						value:     if view.status.duration > 0 {
							f32(view.status.position / view.status.duration * 1000)
						} else {
							0
						}
						on_change: fn (value f32, mut _ gui.Event, mut win gui.Window) {
							mut state := win.state[GuiFoundation]()
							if state.status.ready && state.status.duration > 0 {
								state.player.seek_to = state.status.duration * f64(value) / 1000
								state.seek_drag = win.mouse_is_locked()
							}
						}
					),
					gui_volume_control(view),
				]
			),
		]
	)
}

fn gui_foundation_path(view &GuiFoundation) gui.View {
	return gui.row(
		sizing: gui.fill_fixed
		height: 40
		spacing: 8
		padding: gui.padding_none
		content: [
			gui.input(
				id: 'mf-path'
				id_focus: 201
				sizing: gui.fill_fixed
				height: 40
				text: view.path
				placeholder: 'ローカル .mp4 の絶対パス'
				text_style: gui.TextStyle{family: 'Noto Sans CJK JP', size: 16}
				read_text: fn (win &gui.Window) string { return win.state[GuiFoundation]().path }
				on_text_changed: fn (_ &gui.Layout, text string, mut win gui.Window) {
					mut state := win.state[GuiFoundation]()
					state.path = text
					$if mf_ui_probe ? { state.player.log('mf-path-edit ${text.runes().len}') }
				}
				on_enter: gui_foundation_open
			),
			gui_mf_button('mf-open', 202, '開く', gui_foundation_open),
		]
	)
}

fn gui_watch_heading(view &GuiFoundation) gui.View {
	quality := match view.watch.quality {
		'economy' { '配信画質 軽量' }
		'high' { '配信画質 高画質' }
		else { '配信画質 自動' }
	}
	return gui.row(
		sizing: gui.fill_fixed
		height: 40
		spacing: 8
		padding: gui.padding_none
		content: [
			gui.column(sizing: gui.fill_fit, clip: true, padding: gui.padding_none,
				content: [gui_japanese(view.watch.title, 18, gui.theme().text_style.color)]),
			gui_mf_button('service-quality', 201, quality, gui_request_watch_quality),
			gui_mf_button('service-close', 202, '閉じる', gui_close_watch),
		]
	)
}

fn gui_volume_control(view &GuiFoundation) gui.View {
	return gui.row(
		padding: gui.padding_none
		spacing: 5
		v_align: .middle
		content: [
			gui_japanese('音量', 14, gui.theme().text_style.color),
			gui.range_slider(
				id: 'mf-volume'
				id_focus: 209
				width: 105
				height: 34
				min: 0
				max: 100
				value: f32(view.volume * 100)
				on_change: fn (value f32, mut _ gui.Event, mut win gui.Window) {
					mut state := win.state[GuiFoundation]()
					state.volume = f64(value) / 100
					if mut session := state.player.session {
						session.set_volume(state.volume) or {
							state.player.failure = err.msg()
							return
						}
					}
					state.player.log('mf-volume ${state.volume:.2f}')
				}
			),
		]
	)
}

fn gui_video_view(view &GuiFoundation, width f32, height f32) gui.View {
	mut layers := []gui.View{}
	if view.player.image && view.status.width > 0 && view.status.height > 0 {
		ratio := f32(view.status.width) / view.status.height
		w := if width < height * ratio { width } else { height * ratio }
		h := w / ratio
		left := (width - w) / 2
		top := (height - h) / 2
		layers << gui.column(
			float:          true
			float_offset_x: left
			float_offset_y: top
			padding:        gui.padding_none
			content:        [gui.image(width: w, height: h, image_cache_id: view.player.texture)]
		)
		pitch := h / danmaku.max_active_comments
		if pitch >= 10 {
			for entry in view.player.comments.frame.active {
				style := entry.comment.style
				slot := match style.placement {
					.top { entry.lane }
					.scrolling { danmaku.top_lanes + entry.lane }
					.bottom { danmaku.top_lanes + danmaku.scrolling_lanes + entry.lane }
				}
				size := pitch * 0.70
				text_width := f32(entry.comment.text.runes().len) * size
				mut x := (w - text_width) / 2
				if style.placement == .scrolling {
					x = w - f32(entry.progress()) * (w + text_width)
				}
				if x < 0 || x >= w {
					continue
				}
				color := gui.Color{u8(style.rgb >> 16), u8(style.rgb >> 8), u8(style.rgb), 255}
				layers << gui.column(
					float:          true
					float_offset_x: left + x
					float_offset_y: top + f32(slot) * pitch
					width:          w - x
					height:         pitch
					sizing:         gui.fixed_fixed
					clip:           true
					padding:        gui.padding_none
					content:        [gui_japanese(entry.comment.text, size, color)]
				)
			}
		}
	}
	return gui.column(
		id:      'mf-video'
		width:   width
		height:  height
		sizing:  gui.fixed_fixed
		color:   gui.Color{12, 17, 26, 255}
		clip:    true
		padding: gui.padding_none
		content: layers
	)
}

fn gui_foundation_comments(mut view GuiFoundation, height f32, mut window gui.Window) gui.View {
	comments := view.player.comments
	if view.comment_rows.len != comments.model.list_count() {
		mut rows := []gui.ListBoxOption{cap: comments.model.list_count()}
		for i in 0 .. comments.model.list_count() {
			comment := comments.model.list_comment(i) or { continue }
			rows << gui.list_box_option(i.str(), '${f64(comment.position_ms) / 1000:4.2f}  ${display_line(comment.text, 15)}', i.str())
		}
		view.comment_rows = rows
	}
	row := comments.frame.list_cursor or { -1 }
	return gui.column(
		id:      'mf-comment-panel'
		width:   248
		height:  height
		sizing:  gui.fixed_fixed
		padding: gui.padding_none
		content: [
			gui_japanese(if view.watch == unsafe { nil } && (view.player.trace != none || view.preview) {
				'合成コメント'
			} else {
				'コメント'
			}, 18, gui.theme().text_style.color),
			gui_mf_button('comments-follow', 206, if comments.model.following() {
				'追従 ON'
			} else {
				'再生位置に追従'
			},
				fn (_ &gui.Layout, mut _ gui.Event, mut win gui.Window) {
					mut state := win.state[GuiFoundation]()
					mut model := &state.player.comments.model
					model.set_follow(!model.following())
					gui_comment_tick(mut state.player.comments, i64(state.status.position * 1000))
					if model.following() { gui_follow_comment(mut state) }
				}),
			window.list_box(
				id:           'player-comments'
				data:         view.comment_rows
				id_focus:     207
				id_scroll:    gui_comment_scroll
				height:       height - 115
				sizing:       gui.fill_fill
				selected_ids: if row < 0 { []string{} } else { [row.str()] }
				text_style:   gui.TextStyle{ family: 'Noto Sans CJK JP', size: 14 }
				on_select:    fn (ids []string, mut _ gui.Event, mut win gui.Window) {
					if ids.len == 0 { return }
					mut state := win.state[GuiFoundation]()
					mut comments := &state.player.comments
					comments.model.set_follow(false)
					comments.model.select_list_row(ids[0].int()) or { return }
					comment := comments.model.list_comment(ids[0].int()) or { return }
					comments.target = comment.user_key
					comments.frame = comments.model.frame()
				}
			),
			gui_mf_button('comments-block', 208, 'このユーザーをNG', fn (_ &gui.Layout, mut _ gui.Event, mut win gui.Window) {
				mut state := win.state[GuiFoundation]()
				mut comments := &state.player.comments
				if comments.target == '' { return }
				comments.model.set_user_blocked(comments.target, true) or { return }
				comments.blocked[comments.target] = true
				comments.target = ''
				gui_comment_tick(mut state.player.comments, i64(state.status.position * 1000))
			}),
		]
	)
}

fn gui_comment_tick(mut comments PlayerComments, position i64) {
	comments.position_ms = position
	comments.frame = comments.model.seek(position)
}

fn gui_foundation_open(_ &gui.Layout, mut _ gui.Event, mut window gui.Window) {
	mut view := window.state[GuiFoundation]()
	$if mf_ui_probe ? {
		view.player.log('mf-open-request ${view.path.runes().len}')
	}
	if view.path == '' { return }
	view.player.open(view.path)
	view.status = playback.Status{}
}

fn gui_foundation_toggle(_ &gui.Layout, mut _ gui.Event, mut window gui.Window) {
	mut view := window.state[GuiFoundation]()
	if view.player.stopped {
		gui_reopen_foundation(mut view)
		return
	}
	if mut session := view.player.session {
		status := session.status()
		if !status.ready { return }
		if status.ended {
			gui_reopen_foundation(mut view)
		} else if status.paused {
			session.play() or { view.player.failure = err.msg() }
		} else {
			session.pause() or { view.player.failure = err.msg() }
		}
	}
}

fn gui_reopen_foundation(mut view GuiFoundation) {
	if view.watch != unsafe { nil } {
		gui_open_watch_session(mut view)
		return
	}
	view.player.reopen()
	if mut session := view.player.session {
		session.set_volume(view.volume) or { view.player.failure = err.msg() }
	}
}

fn gui_foundation_stop(_ &gui.Layout, mut _ gui.Event, mut window gui.Window) {
	mut view := window.state[GuiFoundation]()
	if view.player.session == none { return }
	view.player.clear()
	view.player.failure = ''
	view.player.stopped = true
	view.status = playback.Status{}
	gui_comment_tick(mut view.player.comments, 0)
	view.player.log('mf-stopped 0')
}

fn gui_foundation_event(e &gui.Event, mut window gui.Window) {
	mut view := window.state[GuiFoundation]()
	if e.typ == .mouse_scroll && view.observed_layout && view.player.comments.model.list_count() > 0 {
		if layout := window.find_layout_by_id('mf-comment-panel') {
			if layout.shape.point_in_shape(e.mouse_x, e.mouse_y) {
				view.player.comments.model.set_follow(false)
			}
		}
	}
	if e.typ == .mouse_up {
		view.seek_drag = false
	}
}

fn gui_foundation_update(_ f32, data voidptr) {
	mut window := unsafe { &gui.Window(data) }
	mut view := window.state[GuiFoundation]()
	if !view.observed_update {
		view.observed_update = true
		view.player.log('mf-gui-first-update')
	}
	// The gg update callback runs before gui has composed the first layout.
	// Widget lookup and comment scrolling are valid from the next frame.
	if !view.observed_layout {
		return
	}
	gui_track_comment_scroll(mut view, mut window)
	mut player := view.player
	if player.trace != none && !player.controls_logged {
		if view.watch == unsafe { nil } {
			gui_mf_controls(mut player, window)
		} else {
			gui_watch_controls(mut player, window)
		}
	}
	if view.preview {
		return
	}
	if view.watch != unsafe { nil } {
		gui_apply_watch_commands(mut view, mut window)
	}
	old_state := view.status
	old_image := player.image
	mut label := if player.stopped {
		'Media Foundation • 停止 • 0.00 秒'
	} else if view.watch != unsafe { nil } {
		'Media Foundation • ${player.notice}'
	} else {
		'Media Foundation • ローカル MP4 を選択'
	}
	if mut session := player.session {
		if view.watch != unsafe { nil } {
			gui_restore_watch_position(mut view, mut session)
		}
		mut status := session.status()
		if target := player.seek_to {
			if !view.seek_drag && !status.seeking && !status.seek_pending {
				session.seek(target) or { player.failure = err.msg() }
				player.seek_to = none
				player.image = false
				status = session.status()
			}
		}
		if status.error_code != 0 {
			player.failure = 'Media Foundation エラー ${status.error_code} (0x${status.extended_error:08x})'
			player.clear()
		} else {
			seeking := status.seeking || status.seek_pending || player.seek_to != none
			if status.video && (status.ready || status.seeking) {
				tick := session.frame(mut player.rgba) or {
					if !seeking { player.failure = err.msg() }
					playback.VideoTick{}
				}
				if tick.available {
					mut context := window.context()
					context.update_pixel_data(player.texture, player.rgba.data)
					player.image = !seeking
					player.log('mf-frame ${tick.pts} ${status.position:.6f} ${int(status.audio)} ${int(status.warp)}')
				}
			}
			if status.ready && !seeking {
				before := player.comments.frame.list_cursor or { -1 }
				gui_comment_tick(mut player.comments, i64(status.position * 1000))
				after := player.comments.frame.list_cursor or { -1 }
				if after != before && after >= 0 && player.comments.model.following() {
					gui_follow_comment(mut view)
				}
			}
			phase := if status.ended {
				'再生完了'
			} else if seeking {
				'シーク中'
			} else if !status.ready {
				'読み込み中'
			} else if status.paused {
				'一時停止'
			} else {
				'再生中'
			}
			audio := if status.audio {
				'音声トラックあり'
			} else {
				'音声トラックなし'
			}
			label = 'Media Foundation • ${phase} • ${status.position:.2f} / ${status.duration:.2f} 秒 • ${audio}'
			if player.trace != none && player.label != label {
				player.log('mf-clock ${status.position:.6f} ${status.duration:.6f} ${int(status.ready)} ${int(status.paused)} ${int(seeking)} ${int(status.ended)} ${player.comments.position_ms}')
				if player.image && !seeking && player.comments.frame.active.len > 0 {
					player.log('mf-overlay ${player.comments.position_ms} ${player.comments.frame.active.len}')
				}
			}
		}
		view.status = status
	}
	if player.failure != '' {
		label = player.failure
	}
	if player.label != label {
		player.label = label
		player.log('mf-state ${label}')
		window.update_window()
	} else if view.status != old_state || player.image != old_image {
		window.update_window()
	}
	mut context := window.context()
	context.ui_mode = player.session == none && view.watch == unsafe { nil }
	if view.watch != unsafe { nil } {
		mut child := view.watch
		if child.generation != 0 && context.frame >= child.last_report + 15 {
			child.last_report = context.frame
			gui_report_watch(view, 'status')
		}
		if player.trace != none && player.comments.model.list_count() > 0 {
			row := player.comments.frame.list_cursor or { -1 }
			state := '${int(player.comments.model.following())} ${row} ${view.comment_scroll:.5f}'
			if state != view.comment_probe {
				view.comment_probe = state
				player.log('service-gui-list ${state}')
			}
		}
	}
}

fn gui_follow_comment(mut view GuiFoundation) {
	if row := view.player.comments.frame.list_cursor {
		count := view.player.comments.model.list_count()
		if count > 1 { view.comment_scroll_target = f32(row) / (count - 1) }
	}
}

fn gui_track_comment_scroll(mut view GuiFoundation, mut window gui.Window) {
	current := window.scroll_vertical_pct(gui_comment_scroll)
	if !view.comment_scroll_pending && current != view.comment_scroll && view.player.comments.model.following() {
		view.player.comments.model.set_follow(false)
		view.comment_scroll_target = none
		window.update_window()
	}
	view.comment_scroll = current
	view.comment_scroll_pending = false
	if view.watch != unsafe { nil } {
		if saved := view.watch.restore_scroll {
			view.comment_scroll_target = saved
			view.watch.restore_scroll = none
		}
	}
	if requested := view.comment_scroll_target {
		window.scroll_vertical_to_pct(gui_comment_scroll, requested)
		view.comment_scroll = window.scroll_vertical_pct(gui_comment_scroll)
		view.comment_scroll_pending = true
		view.comment_scroll_target = none
		window.update_window()
	}
}

fn gui_watch_controls(mut player FoundationView, window &gui.Window) {
	mut coordinates := []int{cap: 18}
	for id in ['mf-play', 'service-quality', 'mf-seek', 'mf-video', 'comments-follow', 'service-close', 'mf-volume', 'mf-comment-panel'] {
		layout := window.find_layout_by_id(id) or { return }
		s := layout.shape
		if s.width <= 0 { return }
		coordinates << int(if id in ['mf-seek', 'mf-volume'] { s.x } else { s.x + s.width / 2 })
		coordinates << int(if id == 'mf-comment-panel' { s.y + 105 } else { s.y + s.height / 2 })
		if id in ['mf-seek', 'mf-volume'] { coordinates << int(s.width) }
	}
	player.log('service-gui-controls ${coordinates.map(it.str()).join(' ')}')
	player.controls_logged = true
}

fn gui_mf_controls(mut player FoundationView, window &gui.Window) {
	mut coordinates := []int{cap: 13}
	for id in ['mf-path', 'mf-open', 'mf-play', 'mf-stop', 'mf-seek', 'mf-video'] {
		layout := window.find_layout_by_id(id) or { return }
		s := layout.shape
		if s.width <= 0 { return }
		coordinates << int(if id == 'mf-seek' { s.x } else { s.x + s.width / 2 })
		coordinates << int(s.y + s.height / 2)
		if id == 'mf-seek' { coordinates << int(s.width) }
		if id == 'mf-video' {
			player.log('mf-viewport ${int(s.x)} ${int(s.y)} ${int(s.width)} ${int(s.height)}')
		}
	}
	player.log('mf-controls ${coordinates.map(it.str()).join(' ')} ${window.context().scale}')
	player.controls_logged = true
}
