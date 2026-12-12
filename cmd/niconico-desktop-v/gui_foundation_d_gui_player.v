module main

import danmaku
import gg
import gui
import niconico
import math
import os
import playback
import sokol.sapp

const gui_comment_scroll = u32(210)
const gui_seek_focus = u32(205)
const gui_comment_focus = u32(207)

struct GuiVideoBox {
	x      f32
	y      f32
	width  f32
	height f32
}

fn (box GuiVideoBox) contains(x f32, y f32) bool {
	return box.width > 0 && box.height > 0 && x >= box.x && x < box.x + box.width
		&& y >= box.y && y < box.y + box.height
}

@[heap]
struct GuiFoundation {
	font string
mut:
	player                 &FoundationView
	path                   string
	status                 playback.Status
	preview                bool
	seek_drag              bool
	observed_update        bool
	observed_layout        bool
	watch                  &GuiWatchChild = unsafe { nil }
	volume                 f64            = 0.75
	muted                  bool
	speed_index            int = normal_speed_index
	restore_speed          bool
	speed_notice           string
	ng                     GuiCommentNG
	video_click            ?GuiVideoBox
	video_press_x          f32
	video_press_y          f32
	comment_scroll         f32
	comment_scroll_pending bool
	comment_scroll_target  ?f32
	comment_probe          string
	comment_rows           []gui.ListBoxOption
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
		title:        if visitor_build() {
			'Niconico Desktop V - Visitor • 配信プレイヤー'
		} else if view.watch != unsafe { nil } {
			'Niconico Desktop V • 配信プレイヤー'
		} else {
			'Niconico Desktop V • Media Foundation'
		}
		width:        980
		height:       630
		state:        view
		dragndrop:    false
		cursor_blink: true
		on_init:      gui_foundation_init
		on_event:     gui_foundation_event
	)
	window.set_theme(gui_desktop_theme())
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
		view.player.open(view.path, volume: gui_effective_volume(view))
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

fn gui_desktop_theme() gui.Theme {
	return gui.theme_light_bordered.with_colors(
		color_background:   gui.Color{245, 248, 252, 255}
		color_panel:        gui.Color{235, 241, 249, 255}
		color_interior:     gui.Color{255, 255, 255, 255}
		color_hover:        gui.Color{225, 237, 251, 255}
		color_focus:        gui.Color{208, 225, 246, 255}
		color_active:       gui.Color{218, 232, 249, 255}
		color_border:       gui.Color{160, 180, 208, 255}
		color_border_focus: gui.Color{46, 88, 148, 255}
	)
}

fn gui_mf_button(id string, focus u32, width f32, text string, handler fn (&gui.Layout, mut gui.Event, mut gui.Window)) gui.View {
	return gui.button(
		id:       id
		id_focus: focus
		width:    width
		height:   38
		sizing:   gui.fixed_fixed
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
	compact := w < 760
	comment_width := if compact {
		math.max(f32(120), w - 24)
	} else {
		math.min(f32(320), math.max(f32(246), w * f32(.29)))
	}
	comment_height := if compact {
		math.max(f32(125), h * f32(.26))
	} else {
		math.max(f32(130), h - 144)
	}
	video_width := if compact { comment_width } else { math.max(f32(120), w - comment_width - 32) }
	video_height := if compact {
		math.max(f32(100), h - comment_height - 152)
	} else {
		comment_height
	}
	toolbar := if view.watch != unsafe { nil } {
		gui_watch_heading(view, window)
	} else {
		gui_foundation_path(view, window)
	}
	mut list_window := unsafe { &gui.Window(window) }
	panes := [gui_video_view(view, video_width, video_height),
		gui_foundation_comments(mut view, comment_width, comment_height, mut list_window)]
	body := if compact {
		gui.column(sizing: gui.fill_fit, spacing: 8, padding: gui.padding_none, content: panes)
	} else {
		gui.row(sizing: gui.fill_fit, spacing: 8, padding: gui.padding_none, content: panes)
	}
	at := view.player.seek_to or { view.status.position }
	return gui.column(
		width:   w
		height:  h
		sizing:  gui.fixed_fixed
		spacing: 8
		padding: gui.Padding{12, 12, 12, 12}
		content: [
			toolbar,
			gui_japanese(view.player.label + view.speed_notice + '　' + view.ng.notice, 16, gui.theme().text_style.color),
			body,
			gui.row(
				sizing:  gui.fill_fixed
				height:  38
				spacing: 8
				padding: gui.padding_none
				content: [
					gui_mf_button('mf-play', 203, 92, if view.status.ready && !view.status.paused
						&& !view.status.ended && !view.player.stopped {
						'一時停止'
					} else {
						'再生'
					},
						gui_foundation_toggle),
					gui_mf_button('mf-stop', 204, 56, '停止', gui_foundation_stop),
					gui.range_slider(
						id:        'mf-seek'
						id_focus:  gui_seek_focus
						sizing:    gui.fill_fit
						height:    38
						min:       0
						max:       1000
						value:     if view.status.duration > 0 {
							f32(at / view.status.duration * 1000)
						} else {
							0
						}
						on_change: fn (value f32, mut e gui.Event, mut win gui.Window) {
							if e.typ == .key_down { return }
							mut state := win.state[GuiFoundation]()
							if state.status.ready && state.status.duration > 0 {
								state.player.seek_to = state.status.duration * f64(value) / 1000
								state.seek_drag = win.mouse_is_locked()
							}
						}
					),
					gui.row(
						width:   140
						sizing:  gui.fixed_fit
						padding: gui.padding_none
						h_align: .center
						content: [gui_japanese('${gui_playback_clock(at)} / ${gui_playback_clock(view.status.duration)}',
							14, gui.theme().text_style.color)]
					),
					gui_volume_control(view),
				]
			),
		]
	)
}

fn gui_foundation_path(view &GuiFoundation, window &gui.Window) gui.View {
	return gui.row(
		sizing:  gui.fill_fixed
		height:  40
		spacing: 8
		padding: gui.padding_none
		content: [
			gui.input(
				id:              'mf-path'
				id_focus:        201
				sizing:          gui.fill_fixed
				height:          40
				text:            view.path
				placeholder:     'ローカル .mp4 の絶対パス'
				text_style:      gui.TextStyle{ family: 'Noto Sans CJK JP', size: 16 }
				read_text:       fn (win &gui.Window) string {
					return win.state[GuiFoundation]().path
				}
				on_text_changed: fn (_ &gui.Layout, text string, mut win gui.Window) {
					mut state := win.state[GuiFoundation]()
					state.path = text
					$if mf_ui_probe ? {
						state.player.log('mf-path-edit ${text.runes().len}')
					}
				}
				on_enter:        gui_foundation_open
			),
			gui_mf_button('mf-open', 202, 56, '開く', gui_foundation_open),
			gui_speed_select(view, window),
			gui_fullscreen_button(),
		]
	)
}

fn gui_watch_heading(view &GuiFoundation, window &gui.Window) gui.View {
	quality := match view.watch.quality {
		'economy' { '配信画質 軽量' }
		'high' { '配信画質 高画質' }
		else { '配信画質 自動' }
	}
	return gui.row(
		sizing:  gui.fill_fixed
		height:  40
		spacing: 8
		padding: gui.padding_none
		content: [
			gui.column(
				sizing:  gui.fill_fit
				clip:    true
				padding: gui.padding_none
				content: [gui_japanese(view.watch.title, 18, gui.theme().text_style.color)]
			),
			gui_mf_button('service-quality', 201, 144, quality, gui_request_watch_quality),
			gui_speed_select(view, window),
			gui_fullscreen_button(),
			gui_mf_button('service-close', 202, 72, '閉じる', gui_close_watch),
		]
	)
}

fn gui_fullscreen_button() gui.View {
	return gui_mf_button('mf-fullscreen', 214, 120, if sapp.is_fullscreen() {
		'全画面を解除'
	} else {
		'全画面'
	}, fn (_ &gui.Layout, mut _ gui.Event, mut window gui.Window) {
		gui_toggle_fullscreen(mut window)
	})
}

fn gui_toggle_fullscreen(mut window gui.Window) {
	mut view := window.state[GuiFoundation]()
	view.video_click = none
	if view.seek_drag {
		view.seek_drag = false
		view.player.seek_to = none
	}
	sapp.toggle_fullscreen()
	view.player.log('mf-fullscreen ${int(sapp.is_fullscreen())}')
	window.update_window()
}

fn gui_volume_control(view &GuiFoundation) gui.View {
	return gui.row(
		padding: gui.padding_none
		spacing: 5
		v_align: .middle
		content: [
			gui.row(
				width:   78
				sizing:  gui.fixed_fit
				padding: gui.padding_none
				content: [gui_japanese('音量 ${int(view.volume * 100 + .5)}%', 14, gui.theme().text_style.color)]
			),
			gui.range_slider(
				id:        'mf-volume'
				id_focus:  209
				width:     105
				height:    34
				min:       0
				max:       100
				value:     f32(view.volume * 100)
				on_change: fn (value f32, mut _ gui.Event, mut win gui.Window) {
					mut state := win.state[GuiFoundation]()
					next := f64(value) / 100
					if mut session := state.player.session {
						session.set_volume(if state.muted { 0.0 } else { next }) or {
							state.player.failure = err.msg()
							return
						}
					}
					state.volume = next
					state.player.log('mf-volume ${state.volume:.2f}')
				}
			),
			gui_mf_button('mf-mute', 212, 120, if view.muted {
				'ミュート解除'
			} else {
				'ミュート'
			},
				fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
					mut state := w.state[GuiFoundation]()
					gui_toggle_mute(mut state)
				}),
		]
	)
}

fn gui_playback_clock(seconds f64) string {
	n := int(math.max(0.0, seconds))
	if n >= 3600 { return '${n / 3600}:${(n / 60) % 60:02}:${n % 60:02}' }
	return '${n / 60}:${n % 60:02}'
}

fn gui_effective_volume(view &GuiFoundation) f64 {
	return if view.muted { 0.0 } else { view.volume }
}

fn gui_toggle_mute(mut view GuiFoundation) {
	if mut session := view.player.session {
		session.set_volume(if view.muted { view.volume } else { 0.0 }) or {
			view.player.failure = err.msg()
			return
		}
		view.muted = !view.muted
		view.player.log('mf-mute ${int(view.muted)} ${gui_effective_volume(view):.2f}')
	}
}

fn gui_video_view(view &GuiFoundation, width f32, height f32) gui.View {
	mut layers := []gui.View{}
	mut picture := GuiVideoBox{}
	if view.player.image && view.status.width > 0 && view.status.height > 0 {
		ratio := f32(view.status.width) / view.status.height
		w := if width < height * ratio { width } else { height * ratio }
		h := w / ratio
		left := (width - w) / 2
		top := (height - h) / 2
		picture = GuiVideoBox{ x: left, y: top, width: w, height: h }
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
		id:         'mf-video'
		id_focus:   211
		a11y_label: '映像の再生・一時停止'
		on_click:   fn [picture] (layout &gui.Layout, mut e gui.Event, mut w gui.Window) {
			if e.mouse_button != .left || !picture.contains(e.mouse_x, e.mouse_y) { return }
			mut state := w.state[GuiFoundation]()
			state.video_click = GuiVideoBox{
				x:      layout.shape.x + picture.x
				y:      layout.shape.y + picture.y
				width:  picture.width
				height: picture.height
			}
			state.video_press_x = layout.shape.x + e.mouse_x
			state.video_press_y = layout.shape.y + e.mouse_y
		}
		width:      width
		height:     height
		sizing:     gui.fixed_fixed
		color:      gui.Color{12, 17, 26, 255}
		clip:       true
		padding:    gui.padding_none
		content:    layers
	)
}

fn gui_foundation_comments(mut view GuiFoundation, width f32, height f32, mut window gui.Window) gui.View {
	if view.ng.visible { return gui_ng_manager(mut view, width, height, mut window) }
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
		id:       'mf-comment-panel'
		id_focus: gui_comment_focus
		width:    width
		height:   height
		sizing:   gui.fixed_fixed
		padding:  gui.padding_none
		content:  [
			gui_japanese(if view.watch == unsafe { nil } && (view.player.trace != none || view.preview) {
				'合成コメント'
			} else if view.watch != unsafe { nil } {
				view.watch.comment_heading
			} else {
				'コメント一覧'
			}, 18, gui.theme().text_style.color),
			gui.row(sizing: gui.fill_fit, padding: gui.padding_none, spacing: 5, content: [
			gui_mf_button('comments-follow', 206, 132, if comments.model.following() {
				'追従を停止'
			} else {
				'再生位置に追従'
			},
				fn (_ &gui.Layout, mut _ gui.Event, mut win gui.Window) {
					mut state := win.state[GuiFoundation]()
					mut model := &state.player.comments.model
					model.set_follow(!model.following())
					state.player.comments.target = ''
					gui_comment_tick(mut state.player.comments, i64(state.status.position * 1000))
					if model.following() { gui_follow_comment(mut state) }
				}),
			gui_mf_button('ng-manage', 216, 96, 'NG管理', fn (_ &gui.Layout, mut e gui.Event, mut win gui.Window) {
				e.is_handled = true
				mut state := win.state[GuiFoundation]()
				state.ng.visible = true
				state.ng.selection = -1
				win.set_id_focus(if state.ng.rules.len == 0 { u32(217) } else { u32(218) })
			}),
			]),
			window.list_box(
				id:           'player-comments'
				data:         view.comment_rows
				id_scroll:    gui_comment_scroll
				height:       height - 115
				sizing:       gui.fill_fill
				selected_ids: if row < 0 { []string{} } else { [row.str()] }
				text_style:   gui.TextStyle{ family: 'Noto Sans CJK JP', size: 14 }
				on_select:    fn (ids []string, mut _ gui.Event, mut win gui.Window) {
					if ids.len == 0 { return }
					mut state := win.state[GuiFoundation]()
					win.set_id_focus(gui_comment_focus)
					gui_choose_comment(mut state, ids[0].int())
				}
			),
			gui.row(
				sizing:  gui.fill_fit
				spacing: 4
				padding: gui.padding_none
				content: [
					gui_mf_button('comments-seek', 213, 100, '時刻へ移動',
						fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
							mut state := w.state[GuiFoundation]()
							gui_seek_comment(mut state)
						}),
					gui_mf_button('comments-block', 208, 122, 'ユーザーをNG', fn (_ &gui.Layout, mut _ gui.Event, mut win gui.Window) {
						mut state := win.state[GuiFoundation]()
						gui_block_comment(mut state, mut win)
					}),
				]
			),
		]
	)
}

fn gui_choose_comment(mut view GuiFoundation, row int) {
	mut comments := &view.player.comments
	comments.model.set_follow(false)
	comments.model.select_list_row(row) or { return }
	comment := comments.model.list_comment(row) or { return }
	comments.target = comment.user_key
	view.ng.notice = if comment.user_key == '' {
		'この行はNG対象外'
	} else if view.watch == unsafe { nil } {
		'NG対象はこの再生のみ'
	} else if niconico.is_public_comment_id(comment.user_key) {
		'NG対象は全動画'
	} else {
		'NG対象はこの動画のみ'
	}
	comments.frame = comments.model.frame()
}

fn gui_seek_comment(mut view GuiFoundation) {
	if !view.status.ready || view.status.duration <= 0 || view.player.comments.model.following() {
		return
	}
	row := view.player.comments.frame.list_cursor or { return }
	comment := view.player.comments.model.list_comment(row) or { return }
	view.player.seek_to = math.clamp(f64(comment.position_ms) / 1000, 0.0, view.status.duration)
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
	view.speed_index = normal_speed_index
	view.speed_notice = ''
	view.restore_speed = false
	view.player.open(view.path, volume: gui_effective_volume(view))
	view.status = playback.Status{}
}

fn gui_foundation_toggle(_ &gui.Layout, mut e gui.Event, mut window gui.Window) {
	// A Win32 Space key can also generate a character event.
	if e.typ == .char { return }
	mut view := window.state[GuiFoundation]()
	gui_toggle_playback(mut view)
}

fn gui_toggle_playback(mut view GuiFoundation) {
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
	view.player.reopen(volume: gui_effective_volume(view))
	view.restore_speed = view.speed_index != normal_speed_index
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
	if e.typ == .mouse_scroll && !view.ng.visible && view.observed_layout && view.player.comments.model.list_count() > 0 {
		if layout := window.find_layout_by_id('mf-comment-panel') {
			if layout.shape.point_in_shape(e.mouse_x, e.mouse_y) {
				view.player.comments.model.set_follow(false)
			}
		}
	}
	if e.typ == .unfocused {
		view.video_click = none
	}
	if box := view.video_click {
		dx, dy := e.mouse_x - view.video_press_x, e.mouse_y - view.video_press_y
		moved := dx * dx + dy * dy > 36
		if e.typ == .mouse_up {
			if e.mouse_button == .left && !moved && box.contains(e.mouse_x, e.mouse_y) {
				gui_toggle_playback(mut view)
			}
			view.video_click = none
		} else if e.typ == .mouse_move && moved {
			view.video_click = none
		}
	}
	if e.typ == .mouse_up {
		view.seek_drag = false
	}
	if e.typ != .key_down || e.modifiers != .none { return }
	focus := window.id_focus()
	if !e.key_repeat && (e.key_code == .f11 || (e.key_code == .escape && sapp.is_fullscreen())
		|| (focus == 214 && e.key_code in [.enter, .kp_enter])) {
		gui_toggle_fullscreen(mut window)
		return
	}
	if focus == gui_seek_focus {
		gui_player_seek_key(mut view, e.key_code)
	} else if view.ng.visible && focus == 218 {
		last := view.ng.rules.len - 1
		if next := gui_list_destination(view.ng.selection, last, e.key_code) {
			view.ng.selection = next
			if last > 0 { window.scroll_vertical_to_pct(218, f32(next) / last) }
			window.update_window()
		}
	} else if focus == gui_comment_focus && !view.ng.visible {
		gui_comment_key(mut view, e.key_code, mut window)
	}
	if e.key_repeat { return }
	if (e.key_code == .space && focus in [u32(0), 203, 211])
		|| (e.key_code in [.enter, .kp_enter] && focus == 203) {
		gui_toggle_playback(mut view)
	} else if e.key_code == .m && focus !in [u32(201), gui_comment_focus] {
		gui_toggle_mute(mut view)
	}
}

fn gui_player_seek_key(mut view GuiFoundation, key gui.KeyCode) {
	if !view.status.ready || view.status.duration <= 0 { return }
	position := view.player.seek_to or { view.status.position }
	mut target := position
	if key == .left || key == .right {
		target += if key == .left { -5.0 } else { 5.0 }
	} else if key == .page_down || key == .page_up {
		target += if key == .page_down { -30.0 } else { 30.0 }
	} else if key == .home {
		target = 0.0
	} else if key == .end {
		target = view.status.duration
	} else {
		return
	}
	view.player.seek_to = math.clamp(target, 0.0, view.status.duration)
	view.seek_drag = false
}

fn gui_comment_key(mut view GuiFoundation, key gui.KeyCode, mut w gui.Window) {
	last := view.player.comments.model.list_count() - 1
	if last < 0 { return }
	if key in [.enter, .kp_enter] {
		gui_seek_comment(mut view)
		return
	}
	row := view.player.comments.frame.list_cursor or { -1 }
	next := gui_list_destination(row, last, key) or { return }
	gui_choose_comment(mut view, next)
	if last > 0 {
		w.scroll_vertical_to_pct(gui_comment_scroll, f32(next) / f32(last))
	}
}

fn gui_list_destination(row int, last int, key gui.KeyCode) ?int {
	if last < 0 { return none }
	mut next := row
	if key == .up || key == .down {
		next += if key == .up { -1 } else { 1 }
	} else if key == .page_up || key == .page_down {
		next += if key == .page_up { -8 } else { 8 }
	} else if key == .home {
		next = 0
	} else if key == .end {
		next = last
	} else {
		return none
	}
	return math.min(last, math.max(0, next))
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
	if !view.ng.visible { gui_track_comment_scroll(mut view, mut window) }
	$if mf_ui_probe ? {
		if view.player.trace != none { gui_probe_ng(mut view, window) }
	}
	mut player := view.player
	if player.trace != none && !player.controls_logged {
		if volume := window.find_layout_by_id('mf-volume') {
			if mute := window.find_layout_by_id('mf-mute') {
				v, m := volume.shape, mute.shape
				player.log('mf-audio-controls ${int(v.x)} ${int(v.y + v.height / 2)} ${int(v.width)} ${int(m.x + m.width / 2)} ${int(m.y + m.height / 2)}')
			}
		}
		if rate := window.find_layout_by_id('mf-rate') {
			s := rate.shape
			player.log('mf-rate-control ${int(s.x + s.width / 2)} ${int(s.y + s.height / 2)}')
		}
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
		if view.restore_speed && status.ready && !status.seeking && !status.seek_pending
			&& player.seek_to == none && status.error_code == 0 {
			requested := view.speed_index
			view.speed_index = normal_speed_index
			view.restore_speed = false
			gui_change_speed(mut view, mut session, requested)
		}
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
			if view.watch != unsafe { nil } { gui_report_watch(view, 'unavailable') }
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
					if view.watch != unsafe { nil } && status.ready && !seeking
						&& !view.watch.playing_reported && player.failure == '' && !visitor_build() {
						view.watch.playing_reported = true
						gui_report_watch(view, 'playing')
					}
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
	for id in ['mf-play', 'service-quality', 'mf-seek', 'mf-video', 'comments-follow', 'service-close',
		'mf-volume', 'mf-comment-panel'] {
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
	if button := window.find_layout_by_id('mf-fullscreen') {
		s := button.shape
		player.log('mf-fullscreen-control ${int(s.x + s.width / 2)} ${int(s.y + s.height / 2)}')
	}
	player.controls_logged = true
}
