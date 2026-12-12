module main

import danmaku
import gg
import os
import niconico
import playback
import ui

@[heap]
struct FoundationView {
	start_path string
	remote bool
	factory playback.Factory = playback.NativeFactory{backend: playback.default_backend()}
mut:
	selected_path string
	relay &niconico.StreamRelay = unsafe { nil }
	notice string
	stopped bool
	session ?playback.Session
	rgba []u8 = []u8{len: playback.preview_width * playback.preview_height * 4}
	texture int
	image bool
	failure string
	label string
	seek_to ?f64
	comments PlayerComments
	trace ?os.File
	controls_logged bool
}

fn run_foundation_player(font string, path string, factory playback.Factory) {
	mut view := &FoundationView{ start_path: path, factory: factory }
	$if mf_ui_probe ? {
		trace_path := os.getenv('NICO_MF_TEST_TRACE')
		if trace_path != '' {
			view.trace = os.create(trace_path) or { panic(err) }
		}
	}
	mut window := ui.window(
		title: 'Niconico Desktop V • Media Foundation'
		width: 980
		height: 630
		font_path: font
		on_init: view.init
		on_draw: view.draw
		on_quit_request: view.close
		layout: view.layout()
	)
	window.get_ui().gg.ui_mode = false
	ui.run(window)
	view.close(window)
	if mut trace := view.trace {
		trace.close()
	}
}

fn (mut view FoundationView) layout() &ui.Stack {
	return ui.column(
		margin_: 18
		spacing: 8
		widths: ui.stretch
		heights: [42.0, 30.0, f64(ui.stretch), 38.0]
		children: [
			ui.row(widths: [f64(ui.stretch), 94.0], heights: ui.stretch, spacing: 8,
				children: [
					ui.textbox(id: 'mf-path', placeholder: 'ローカル .mp4 の絶対パス',
						height: 40, fitted_height: true, on_enter: view.open_text),
					ui.button(id: 'mf-open', text: '開く', on_click: view.open_button),
				]),
			ui.label(id: 'mf-status', text: 'Media Foundation • ローカル MP4 を選択'),
			ui.row(widths: [f64(ui.stretch), 250.0], heights: ui.stretch, spacing: 8,
				children: [ui.canvas(id: 'mf-video'), view.comments.comment_panel(view.trace != none)]),
			ui.row(widths: [150.0, 90.0, f64(ui.stretch)], heights: ui.stretch, spacing: 8,
				children: [
					ui.button(id: 'mf-play', text: '再生 / 一時停止', on_click: view.toggle),
					ui.button(id: 'mf-stop', text: '停止', on_click: view.stop),
					ui.slider(id: 'mf-seek', orientation: .horizontal, max: 1000,
						focus_on_thumb_only: false, on_value_changed: view.ruler),
				]),
		]
	)
}

fn (mut view FoundationView) init(window &ui.Window) {
	view.log('mf-init')
	mut gfx := window.get_ui().gg
	view.texture = gfx.new_streaming_image(playback.preview_width, playback.preview_height, 4,
		min_filter: .nearest
		mag_filter: .nearest
	)
	if view.trace != none && !view.remote {
		timeline := synthetic_comments() or { danmaku.Timeline{} }
		view.comments.set_comment_timeline(window, timeline, true)
	}
	if view.start_path != '' {
		view.open(view.start_path)
	}
	view.log('mf-init-done ${view.failure}')
}

fn (mut view FoundationView) open_text(mut box ui.TextBox) {
	view.open(box.get_text())
}

fn (mut view FoundationView) open_button(button &ui.Button) {
	view.open(button.ui.window.get_or_panic[ui.TextBox]('mf-path').get_text())
}

fn (mut view FoundationView) open(path string, start playback.StartOptions) {
	if path == '' { return }
	view.clear()
	view.selected_path = path
	view.stopped = false
	view.failure = ''
	view.session = view.factory.open(playback.Source{kind: .local_mp4, path: path, start: start}) or {
		view.failure = err.msg()
		return
	}
}

fn (mut view FoundationView) clear() {
	if mut session := view.session {
		session.close()
	}
	view.session = none
	view.image = false
	view.seek_to = none
}

fn (mut view FoundationView) close(_ &ui.Window) {
	view.clear()
}

fn (mut view FoundationView) open_relay(start playback.StartOptions) {
	view.clear()
	view.stopped = false
	view.failure = ''
	view.session = view.factory.open(playback.Source{kind: .authorized_relay, relay: view.relay, start: start}) or {
		view.failure = err.msg()
		return
	}
}

fn (mut view FoundationView) reopen(start playback.StartOptions) {
	if view.remote {
		if view.relay != unsafe { nil } && view.relay.alive() {
			view.open_relay(start)
		}
	} else {
		view.open(view.selected_path, start)
	}
}

fn (mut view FoundationView) toggle(_ &ui.Button) {
	if view.stopped {
		view.reopen()
		return
	}
	if mut session := view.session {
		state := session.status()
		if !state.ready { return }
		if state.ended {
			view.reopen()
		} else if state.paused {
			session.play() or { view.failure = err.msg() }
		} else {
			session.pause() or { view.failure = err.msg() }
		}
	}
}

fn (mut view FoundationView) stop(button &ui.Button) {
	if view.session == none {
		return
	}
	view.clear()
	view.failure = ''
	view.stopped = true
	window := button.ui.window
	mut slider := window.get_or_panic[ui.Slider]('mf-seek')
	slider.val = 0
	view.comments.tick_comments(window, 0)
	view.log('mf-stopped ${view.comments.position_ms}')
}

fn (mut view FoundationView) ruler(slider &ui.Slider) {
	if session := view.session {
		state := session.status()
		if state.ready && state.duration > 0 {
			view.seek_to = state.duration * f64(slider.val) / slider.max
		}
	}
}

fn (mut view FoundationView) draw(window &ui.Window) {
	view.comments.show_comment_controls(window)
	if view.trace != none && !view.controls_logged && !view.remote {
		play := window.get_or_panic[ui.Button]('mf-play')
		stop := window.get_or_panic[ui.Button]('mf-stop')
		ruler := window.get_or_panic[ui.Slider]('mf-seek')
		canvas := window.get_or_panic[ui.Canvas]('mf-video')
		path := window.get_or_panic[ui.TextBox]('mf-path')
		open_btn := window.get_or_panic[ui.Button]('mf-open')
		if path.width > 0 && play.width > 0 && ruler.width > 0 && canvas.width > 0 {
			view.log('mf-controls ${path.x + path.width / 2} ${path.y + path.height / 2} ${open_btn.x + open_btn.width / 2} ${open_btn.y + open_btn.height / 2} ${play.x + play.width / 2} ${play.y + play.height / 2} ${stop.x + stop.width / 2} ${stop.y + stop.height / 2} ${ruler.x} ${ruler.y + ruler.height / 2} ${ruler.width} ${canvas.x + canvas.width / 2} ${canvas.y + canvas.height / 2} ${window.get_ui().gg.scale}')
			view.controls_logged = true
		}
	}
	mut message := if view.stopped {
		'${view.factory.name()} • 停止 • 0.00 秒'
	} else if view.remote {
		'${view.factory.name()} • ${view.notice}'
	} else {
		'Media Foundation • ローカル MP4 を選択'
	}
	if mut session := view.session {
		mut state := session.status()
		mut slider := window.get_or_panic[ui.Slider]('mf-seek')
		// Serialize seek submissions so the completion belongs to this request.
		if !slider.dragging && !state.seeking && !state.seek_pending {
			if seconds := view.seek_to {
				session.seek(seconds) or { view.failure = err.msg() }
				view.seek_to = none
				view.image = false
				state = session.status()
			} else if state.duration > 0 {
				slider.val = f32(state.position / state.duration * slider.max)
			}
		}
		if state.error_code != 0 {
			view.failure = '${view.factory.name()} エラー ${state.error_code} (0x${state.extended_error:08x})'
			view.clear()
		} else {
			// Keep driving the Media Engine frame tick while a paused seek
			// is outstanding. The displayed image stays hidden until it lands.
			if state.video && (state.ready || state.seeking) {
				tick := session.frame(mut view.rgba) or {
					if !state.seeking {
						view.failure = err.msg()
					}
					playback.VideoTick{}
				}
				if tick.available {
					window.get_ui().gg.update_pixel_data(view.texture, view.rgba.data)
					view.image = true
					if view.trace != none {
						view.log('mf-frame ${tick.pts} ${state.position:.6f} ${int(state.audio)} ${int(state.warp)}')
					}
				}
			}
			seeking_comments := state.seeking || state.seek_pending || view.seek_to != none
			settled := state.ready && !seeking_comments
			comments := if settled {
				view.comments.tick_comments(window, i64(state.position * 1e9))
			} else {
				view.comments.frame
			}
			if view.image && !state.seeking && state.width > 0 && state.height > 0 {
				canvas := window.get_or_panic[ui.Canvas]('mf-video')
				width := min_int(canvas.width, canvas.height * state.width / state.height)
				height := width * state.height / state.width
				rect := gg.Rect{
					x: f32(canvas.x + (canvas.width - width) / 2)
					y: f32(canvas.y + (canvas.height - height) / 2)
					width: f32(width)
					height: f32(height)
				}
				window.get_ui().gg.draw_image_by_id(rect.x, rect.y, rect.width, rect.height, view.texture)
				if settled {
					draw_danmaku(window, rect, comments.active)
					$if watch_ui_probe ? {
						if view.trace != none && view.remote {
							mut latest := i64(-1)
							for entry in comments.active {
								if entry.comment.position_ms > latest {
									latest = entry.comment.position_ms
								}
							}
							view.log('service-overlay ${comments.position_ms} ${latest}')
						}
					}
				}
			}
			phase := if state.ended { '再生完了' } else if seeking_comments { 'シーク中' } else if !state.ready { '読み込み中' } else if state.paused { '一時停止' } else { '再生中' }
			audio := if state.audio { '音声トラックあり' } else { '音声トラックなし' }
			message = 'Media Foundation • ${phase} • ${state.position:.2f} / ${state.duration:.2f} 秒 • ${audio}'
			if view.trace != none && view.label != message {
				view.log('mf-clock ${state.position:.6f} ${state.duration:.6f} ${int(state.ready)} ${int(state.paused)} ${int(seeking_comments)} ${int(state.ended)} ${view.comments.position_ms}')
			}
		}
	}
	if view.failure != '' { message = view.failure }
	if view.label != message {
		view.label = message
		mut label := window.get_or_panic[ui.Label]('mf-status')
		label.set_text(message)
		view.log('mf-state ${message}')
	}
}

fn (mut view FoundationView) log(line string) {
	if mut trace := view.trace {
		trace.writeln(line) or { panic(err) }
		trace.flush()
	}
}

fn min_int(a int, b int) int {
	return if a < b { a } else { b }
}
