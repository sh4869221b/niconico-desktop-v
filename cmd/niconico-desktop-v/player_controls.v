module main

import gg
import time
import ui

fn (view &PlayerView) layout() &ui.Stack {
	return ui.column(
		margin_:  18
		spacing:  8
		widths:   ui.stretch
		heights:  [34.0, 26.0, ui.stretch, 30.0, 40.0]
		children: [
			ui.label(id: 'player-title', clipping: true, text_size: 22),
			ui.label(id: 'player-status', clipping: true, text_size: 15),
			ui.row(
				spacing:  12
				widths:   [ui.stretch, 280.0]
				heights:  ui.stretch
				children: [ui.canvas(id: 'player-video'), view.comment_panel(true)]
			),
			ui.row(
				spacing:  10
				widths:   [ui.compact, ui.stretch]
				heights:  ui.stretch
				children: [ui.label(text: '再生位置', justify: ui.center_left),
					ui.slider(
						id:                  'player-seek'
						orientation:         .horizontal
						max:                 1000
						focus_on_thumb_only: false
						on_value_changed:    view.seek
					)]
			),
			ui.row(
				spacing:  8
				widths:   [104.0, 78.0, 122.0, 78.0, 66.0, 78.0]
				heights:  ui.stretch
				children: [
					ui.button(
						id:       'player-play'
						text:     '再生'
						width:    104
						height:   40
						on_click: view.play_button
					),
					ui.button(id: 'player-stop', text: '停止', on_click: view.stop_button),
					ui.button(
						id:       'player-mute'
						text:     'ミュート'
						width:    122
						height:   40
						on_click: view.toggle_mute
					),
					ui.button(id: 'volume-down', text: '音量 −', on_click: view.volume_down),
					ui.label(id: 'volume-status', justify: ui.center_left),
					ui.button(id: 'volume-up', text: '音量 ＋', on_click: view.volume_up),
				]
			),
		]
	)
}

fn (view &PlayerView) video_rect(window &ui.Window) gg.Rect {
	canvas := window.get_or_panic[ui.Canvas]('player-video')
	source_width, source_height := if view.stream != unsafe { nil } {
		stream_width, stream_height
	} else {
		demo_width, demo_height
	}
	width := min_int(canvas.width, canvas.height * source_width / source_height)
	height := width * source_height / source_width
	return gg.Rect{
		x:      f32(canvas.x + (canvas.width - width) / 2)
		y:      f32(canvas.y + (canvas.height - height) / 2)
		width:  f32(width)
		height: f32(height)
	}
}

fn (view &PlayerView) in_video(window &ui.Window, event ui.MouseEvent) bool {
	rect := view.video_rect(window)
	return event.x >= rect.x && event.x < rect.x + rect.width && event.y >= rect.y
		&& event.y < rect.y + rect.height
}

fn (mut view PlayerView) video_press(window &ui.Window, event ui.MouseEvent) {
	view.video_pressed = event.button == .left && view.in_video(window, event)
	if event.button == .right {
		view.target_comment_at(window, event)
	}
}

fn (mut view PlayerView) video_release(window &ui.Window, event ui.MouseEvent) {
	view.comments.right_release = event.button == .right
	if view.video_pressed && event.button == .left && view.in_video(window, event) {
		view.toggle_playback()
	}
	view.video_pressed = false
}

fn (mut view PlayerView) play_button(_ &ui.Button) {
	view.toggle_playback()
}

fn (mut view PlayerView) stop_button(_ &ui.Button) {
	if view.stream != unsafe { nil } {
		view.scrubbing = false
		view.stopped = true
		view.picture = -1
		view.stream.reset(0, false)
		return
	}
	clip := view.clip or { return }
	view.scrubbing = false
	view.stopped = true
	view.move_playback(clip, 0, false)
}

fn (mut view PlayerView) toggle_playback() {
	if view.stream != unsafe { nil } {
		mut player := view.stream
		now := i64(time.sys_mono_now())
		position := player.position(now)
		view.stopped = false
		if player.index.count > 0 && position >= player.index.duration() {
			view.picture = -1
			player.reset(0, true)
		} else if player.failure != '' {
			view.picture = -1
			player.reset(position, true)
		} else {
			player.set_running(!player.running, now)
		}
		return
	}
	clip := view.clip or { return }
	now := view.clock.at(i64(time.sys_mono_now()))
	if now >= clip.duration_ns {
		view.move_playback(clip, 0, true)
	} else {
		view.move_playback(clip, now, !view.clock.running)
	}
}

fn (mut view PlayerView) move_playback(clip DemoClip, position i64, running bool) {
	if running {
		view.stopped = false
	}
	view.audio.stop()
	view.audio_status = if !running {
		'音声停止'
	} else if view.muted || view.volume == 0 {
		'無音'
	} else {
		view.audio.start(clip, position, view.volume)
	}
	view.clock.move_to(position, running, i64(time.sys_mono_now()))
}

fn (mut view PlayerView) seek(slider &ui.Slider) {
	if view.stream != unsafe { nil } {
		duration := view.stream.index.duration()
		if duration == 0 {
			return
		}
		view.stopped = false
		if !view.scrubbing {
			view.resume_seek = view.stream.running
			view.scrubbing = true
			view.stream.set_running(false, i64(time.sys_mono_now()))
		}
		view.stream_seek_ns = i64(f64(slider.val) * duration / slider.max)
		if view.stream_seek_ns < 0 {
			view.stream_seek_ns = 0
		} else if view.stream_seek_ns > duration {
			view.stream_seek_ns = duration
		}
		return
	}
	clip := view.clip or { return }
	view.stopped = false
	if !view.scrubbing {
		now := view.clock.at(i64(time.sys_mono_now()))
		view.resume_seek = view.clock.running && now < clip.duration_ns
		view.scrubbing = true
		view.audio.stop()
		view.audio_status = '音声停止'
	}
	position := i64(f64(slider.val) * clip.duration_ns / slider.max)
	target := if position > clip.duration_ns {
		clip.duration_ns
	} else if position < 0 {
		i64(0)
	} else {
		position
	}
	view.clock.move_to(target, false, i64(time.sys_mono_now()))
}

fn (mut view PlayerView) finish_seek(window &ui.Window, clip DemoClip) {
	if view.scrubbing && !window.get_or_panic[ui.Slider]('player-seek').dragging {
		view.scrubbing = false
		position := view.clock.position_ns
		view.move_playback(clip, position, view.resume_seek && position < clip.duration_ns)
	}
}

fn (mut view PlayerView) toggle_mute(_ &ui.Button) {
	if view.clip != none || view.stream != unsafe { nil } {
		view.muted = !view.muted
		view.apply_volume()
	}
}

fn (mut view PlayerView) volume_down(_ &ui.Button) {
	if (view.clip != none || view.stream != unsafe { nil }) && view.volume > 0 {
		view.volume -= 25
		view.apply_volume()
	}
}

fn (mut view PlayerView) volume_up(_ &ui.Button) {
	if (view.clip != none || view.stream != unsafe { nil }) && view.volume < 100 {
		view.volume += 25
		view.apply_volume()
	}
}

fn (mut view PlayerView) apply_volume() {
	if view.stream != unsafe { nil } {
		view.stream.gain(view.volume, view.muted)
		return
	}
	clip := view.clip or { return }
	now := view.clock.at(i64(time.sys_mono_now()))
	if view.clock.running && now < clip.duration_ns {
		view.move_playback(clip, now, true)
	}
}

fn (view &PlayerView) show_controls(window &ui.Window, ready bool, playing bool, ended bool) {
	mut play := window.get_or_panic[ui.Button]('player-play')
	play.disabled = !ready
	mut stop := window.get_or_panic[ui.Button]('player-stop')
	stop.disabled = !ready || view.stopped
	play_label := if ended {
		'もう一度'
	} else if playing {
		'一時停止'
	} else {
		'再生'
	}
	if play.text != play_label {
		play.set_text(play_label)
	}

	mut mute := window.get_or_panic[ui.Button]('player-mute')
	mute.disabled = !ready
	mute_label := if view.muted { 'ミュート解除' } else { 'ミュート' }
	if mute.text != mute_label {
		mute.set_text(mute_label)
	}

	mut down := window.get_or_panic[ui.Button]('volume-down')
	mut up := window.get_or_panic[ui.Button]('volume-up')
	down.disabled = !ready || view.volume == 0
	up.disabled = !ready || view.volume == 100
	mut level := window.get_or_panic[ui.Label]('volume-status')
	level.set_text('${view.volume}%')
	if !ready {
		mut seek := window.get_or_panic[ui.Slider]('player-seek')
		seek.val = 0
	}
}
