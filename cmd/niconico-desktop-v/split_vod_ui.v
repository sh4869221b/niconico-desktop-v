module main

$if stream_trace ? {
	import crypto.sha256
}
import sync
import sync.stdatomic
import time
import ui

@[heap]
struct SplitVodView {
	seek_fixture     bool
	local_mode       bool
	x264_tail_compat bool
mut:
	playback        &SplitVodPlayback
	sink            StreamAudio
	worker          ?thread
	texture         int
	rgba            []u8
	has_image       bool
	visible_end     i64
	device          bool
	started         bool
	stage           string
	queue_sample_ns u64
	fixture_proved  bool
	wants_play      bool
	device_failed   bool
	position_status string
	local_probe     &LocalVodUiProbe = unsafe { nil }
}

fn new_split_playback(port int, generation u64, seek_fixture bool, point ?SplitSeekFixturePoint,
	local_path string, x264_tail_compat bool) &SplitVodPlayback {
	return &SplitVodPlayback{
		port:             port
		epoch:            &StreamEpoch{
			value: generation
		}
		generation:       generation
		seek_fixture:     seek_fixture
		point:            point
		local_path:       local_path
		x264_tail_compat: x264_tail_compat
		queue:            new_stream_audio_queue()
		lock:             sync.new_mutex()
		pictures:         []SplitVodPicture{cap: 12}
	}
}

fn run_split_vod_player(font_path string, port int, seek_fixture bool, local_mode bool,
	x264_tail_compat bool) {
	mut view := &SplitVodView{
		seek_fixture:     seek_fixture
		local_mode:       local_mode
		x264_tail_compat: x264_tail_compat
		wants_play:       !seek_fixture && !local_mode
		playback:         new_split_playback(port, 1, seek_fixture, none, '', false)
		rgba:             []u8{len: stream_width * stream_height * 4, init: 255}
	}
	mut window := ui.window(
		title:           if local_mode {
			'Niconico Desktop V • ローカル分離HLS検証'
		} else {
			'Niconico Desktop V • 分離VOD検証'
		}
		width:           840
		height:          610
		font_path:       font_path
		on_init:         view.init
		on_draw:         view.draw
		on_quit_request: view.close
		layout:          view.split_layout()
	)
	window.ui.gg.ui_mode = false
	ui.run(window)
	view.close(window)
}

fn (mut view SplitVodView) split_layout() &ui.Stack {
	mut heights := [f64(34), 27, 24]
	mut widgets := [
		ui.Widget(ui.label(
			text:      if view.local_mode {
				'ローカル fMP4 • 分離映像と音声'
			} else {
				'合成 fMP4 • 分離映像と音声'
			}
			text_size: 22
		)),
		ui.label(id: 'split-status', text: '準備中'),
		ui.label(
			text:      if view.seek_fixture {
				'検証素材の固定点のみ • 任意位置・編集トリム未対応'
			} else {
				'先頭から再生 • 編集トリム・シーク未対応'
			}
			text_size: 14
		),
	]
	if view.local_mode {
		heights << f64(40)
		widgets << ui.row(
			spacing:  8
			widths:   [f64(ui.stretch), 96.0]
			heights:  ui.stretch
			children: [
				ui.textbox(
					id:            'local-master'
					height:        40
					fitted_height: true
					placeholder:   'マスター .m3u8 の絶対パス'
					on_enter:      view.open_local_text
				),
				ui.button(id: 'local-open', text: '開く', on_click: view.open_local_button),
			]
		)
		$if local_vod_ui_probe ? {
			heights << f64(38)
			widgets << ui.row(
				widths:   [140.0]
				heights:  ui.stretch
				children: [
					ui.button(
						id:       'local-play'
						text:     '再生 / 一時停止'
						on_click: view.play_button
					),
				]
			)
		}
	}
	if view.seek_fixture {
		heights << [f64(28), 42, 42]
		widgets << ui.label(
			id:   'split-seek-position'
			text: '選択 先頭 • 再生位置 0.000 秒'
		)
		widgets << ui.row(
			spacing:  8
			widths:   [135.0, 144.0, 144.0, 185.0]
			heights:  ui.stretch
			children: [
				ui.button(
					id:       'split-play'
					text:     '再生 / 一時停止'
					on_click: view.play_button
				),
				ui.button(
					id:       'split-idr'
					text:     split_seek_points[0].label
					on_click: view.seek_button
				),
				ui.button(
					id:       'split-b'
					text:     split_seek_points[1].label
					on_click: view.seek_button
				),
				ui.button(
					id:       'split-retry'
					text:     '断片の再試行'
					on_click: view.retry_button
				),
			]
		)
		widgets << ui.row(
			spacing:  8
			widths:   [184.0, 192.0, 192.0]
			heights:  ui.stretch
			children: [
				ui.button(
					id:       'split-aac'
					text:     split_seek_points[2].label
					on_click: view.seek_button
				),
				ui.button(
					id:       'split-aac-boundary'
					text:     split_seek_points[3].label
					on_click: view.seek_button
				),
				ui.button(
					id:       'split-aac-after'
					text:     split_seek_points[4].label
					on_click: view.seek_button
				),
			]
		)
	}
	heights << ui.stretch
	widgets << ui.canvas(id: 'split-video')
	return ui.column(
		margin_:  18
		spacing:  8
		widths:   ui.stretch
		heights:  ui.Size(heights)
		children: widgets
	)
}

fn (mut view SplitVodView) open_local_text(mut field ui.TextBox) {
	view.open_local(field.get_text())
}

fn (mut view SplitVodView) open_local_button(button &ui.Button) {
	field := button.ui.window.get_or_panic[ui.TextBox]('local-master')
	view.open_local(field.get_text())
}

fn (mut view SplitVodView) open_local(path string) {
	if path == '' {
		return
	}
	view.replace_playback(new_split_playback(0, view.playback.generation + 1, false, none, path,
		view.x264_tail_compat))
	$if local_vod_ui_probe ? {
		if view.local_probe != unsafe { nil } {
			view.local_probe.opened()
			$if vod_dxgi_trace ? {
				view.playback.frame_trace = view.local_probe.frame_trace
			}
		}
	}
	view.wants_play = true
	view.begin_worker()
}

fn (mut view SplitVodView) retry_button(_ &ui.Button) {
	view.playback.request_retry()
}

fn (mut view SplitVodView) play_button(_ &ui.Button) {
	state := view.playback.snapshot()
	if state.failure != '' {
		return
	}
	if view.local_mode && view.local_probe != unsafe { nil } {
		if !view.started
			|| (state.finished && view.playback.queue.queued_frames() == 0
			&& view.playback.occupancy() == 0) {
			return
		}
	} else if !view.fixture_proved {
		return
	}
	view.wants_play = !view.wants_play
	if view.started {
		view.playback.queue.set_running(view.wants_play)
	}
	$if local_vod_ui_probe ? {
		if view.local_probe != unsafe { nil } {
			view.local_probe.control(view.wants_play, view.playback.queue.read_frames())
		}
	}
}

fn (mut view SplitVodView) seek_button(button &ui.Button) {
	if !view.fixture_proved {
		return
	}
	index := match button.id {
		'split-idr' { 0 }
		'split-b' { 1 }
		'split-aac' { 2 }
		'split-aac-boundary' { 3 }
		'split-aac-after' { 4 }
		else { return }
	}

	point := split_seek_points[index]
	port := view.playback.port
	generation := view.playback.generation + 1
	view.replace_playback(new_split_playback(port, generation, true, point, '', false))
	view.begin_worker()
}

fn (mut view SplitVodView) replace_playback(next &SplitVodPlayback) {
	view.retire_generation()
	view.playback = next
	view.device = false
	view.device_failed = false
	view.started = false
	view.has_image = false
	view.visible_end = 0
	view.stage = ''
}

fn (mut view SplitVodView) begin_worker() {
	view.playback.queue.set_gain(75)
	$if stream_trace ? {
		if view.seek_fixture {
			at := if point := view.playback.point { point.sample } else { split_seek_fixture_origin }
			println('splitseek generation ${view.playback.generation} ${at} ${int(view.wants_play)} ${time.sys_mono_now()}')
		}
	}
	view.worker = spawn split_vod_worker(mut view.playback)
}

fn (mut view SplitVodView) init(window &ui.Window) {
	mut graphics := window.get_ui().gg
	view.texture = graphics.new_streaming_image(stream_width, stream_height, 4,
		min_filter: .nearest
		mag_filter: .nearest
	)
	if view.local_mode {
		$if local_vod_ui_probe ? {
			view.local_probe = new_local_vod_ui_probe()
		}
		return
	}
	if !view.seek_fixture {
		view.device = view.sink.start(view.playback.queue)
		view.device_failed = !view.device
	}
	if view.seek_fixture || view.device {
		view.begin_worker()
	}
}

fn (mut view SplitVodView) close(_ &ui.Window) {
	view.retire_generation()
	$if local_vod_ui_probe ? {
		if view.local_probe != unsafe { nil } {
			view.local_probe.close()
			view.local_probe = unsafe { nil }
		}
	}
}

fn (mut view SplitVodView) retire_generation() {
	stdatomic.store_u64(&view.playback.epoch.value, 0)
	$if local_vod_ui_probe ? {
		if view.local_probe != unsafe { nil } {
			view.local_probe.join_clock()
		}
	}
	view.sink.stop()
	if worker := view.worker {
		worker.wait()
		$if stream_trace ? {
			println('split closed ${view.playback.queue.read_frames()}')
			if view.seek_fixture {
				println('splitseek retired ${view.playback.generation} ${time.sys_mono_now()} ${view.playback.queue.read_frames()}')
			}
		}
		view.worker = none
	}
}

fn (mut view SplitVodView) draw(window &ui.Window) {
	$if local_vod_ui_probe ? {
		if view.local_probe != unsafe { nil } {
			view.local_probe.before_draw()
		}
	}
	mut playback := view.playback
	state := playback.snapshot()
	if state.fixture_proved {
		view.fixture_proved = true
	}
	if view.seek_fixture && state.failure != '' && view.wants_play {
		view.wants_play = false
		playback.queue.set_running(false)
	}
	read := playback.queue.read_frames()
	$if vod_dxgi_trace ? {
		if view.local_probe != unsafe { nil } && view.local_probe.clock_trace != unsafe { nil } {
			view.local_probe.clock_trace.draw(read)
		}
	}
	// Written can change on the producer thread. Load it after the consumed
	// cursor, which cannot include samples from any earlier written position.
	written := i64(stdatomic.load_u64(&playback.queue.written))
	$if split_endurance_trace ? {
		sample_ns := time.sys_mono_now()
		if sample_ns - view.queue_sample_ns >= 100_000_000 {
			view.queue_sample_ns = sample_ns
			println('split queue ${sample_ns} ${read} ${playback.occupancy()} ${written - read}')
		}
	}
	if state.configured
		&& (view.started || written >= split_vod_preroll || state.preroll_blocked || state.finished) {
		if picture := playback.take(state.origin + read) {
			fill_demo_rgba(picture.frame, mut view.rgba)
			mut graphics := window.get_ui().gg
			$if vod_dxgi_trace ? {
				if playback.frame_trace != unsafe { nil } {
					id := local_vod_frame_id(picture.at, picture.end, state.origin)
					if id > 0 && id < playback.frame_trace.frames.len {
						playback.frame_trace.frames[id].upload_begin = time.sys_mono_now()
					}
				}
			}
			graphics.update_pixel_data(view.texture, view.rgba.data)
			$if vod_dxgi_trace ? {
				if playback.frame_trace != unsafe { nil } {
					id := local_vod_frame_id(picture.at, picture.end, state.origin)
					if id > 0 && id < playback.frame_trace.frames.len {
						playback.frame_trace.frames[id].upload_end = time.sys_mono_now()
					}
				}
			}
			view.has_image = true
			view.visible_end = picture.end
			$if local_vod_ui_probe ? {
				if view.local_probe != unsafe { nil } {
					view.local_probe.picture(picture, state.origin, read)
				}
			}
			$if stream_trace ? {
				now := time.sys_mono_now()
				digest := sha256.sum(view.rgba).hex()
				println('split picture ${picture.at} ${picture.end} ${read} ${now} ${digest}')
				if view.seek_fixture {
					println('splitseek picture ${playback.generation} ${picture.at} ${picture.end} ${read} ${now} ${digest}')
				}
			}
			playback.release()
		}
		if view.wants_play && !view.started && written > 0
			&& (state.failure == '' || written >= split_vod_preroll) {
			view.start_audio(mut playback, read)
		}
	}
	if view.has_image && state.origin + read < view.visible_end {
		canvas := window.get_or_panic[ui.Canvas]('split-video')
		width := min_int(canvas.width, canvas.height * stream_width / stream_height)
		height := width * stream_height / stream_width
		if width > 0 && height > 0 {
			window.get_ui().gg.draw_image_by_id(f32(canvas.x + (canvas.width - width) / 2), f32(
				canvas.y + (canvas.height - height) / 2), f32(width), f32(height), view.texture)
			$if local_vod_ui_probe ? {
				if view.local_probe != unsafe { nil } {
					view.local_probe.draw_marker(window.get_ui().gg)
				}
			}
		}
	}
	$if local_vod_ui_probe ? {
		if view.local_probe != unsafe { nil } {
			view.local_probe.sample(window, read, written, playback.occupancy())
		}
	}
	stage := if view.local_mode && playback.local_path == '' {
		'非暗号化のローカルマスタープレイリストを選択してください。'
	} else if view.device_failed {
		'48 kHzステレオ音声を開始できません。'
	} else if state.failure != '' {
		'取得・復号エラー: ${state.failure}'
	} else if state.retry_id != 0 {
		'断片の受信に失敗 • 再試行できます'
	} else if view.started && state.finished && read == written && playback.occupancy() == 0 {
		view.wants_play = false
		'再生完了'
	} else if (view.seek_fixture || view.local_probe != unsafe { nil }) && !view.wants_play
		&& state.configured {
		if view.started {
			'一時停止'
		} else {
			'停止中'
		}
	} else if !view.started || playback.queue.is_starved() {
		'バッファリング'
	} else {
		'再生中'
	}
	if view.stage != stage {
		view.stage = stage
		mut label := window.get_or_panic[ui.Label]('split-status')
		label.set_text(stage)
		$if local_vod_ui_probe ? {
			if view.local_probe != unsafe { nil } {
				view.local_probe.stage(stage, read, written)
			}
		}
		$if stream_trace ? {
			println('split stage ${time.sys_mono_now()} ${read} ${stage}')
			if view.seek_fixture {
				println('splitseek stage ${playback.generation} ${read} ${stage}')
			}
		}
	}
	if view.seek_fixture {
		view.update_seek_position(window, state, read)
	}
}

fn (mut view SplitVodView) start_audio(mut playback SplitVodPlayback, read i64) {
	if !view.device {
		if view.device_failed {
			return
		}
		$if local_vod_ui_probe ? {
			if view.local_probe != unsafe { nil } && view.local_probe.software_clock {
				view.local_probe.start_clock(playback.queue, playback.epoch, playback.generation)
				view.started = true
				playback.queue.set_running(true)
				return
			}
		}
		view.device = view.sink.start(playback.queue)
		view.device_failed = !view.device
		$if local_vod_ui_probe ? {
			if view.local_probe != unsafe { nil } {
				view.local_probe.log('audio_api ${int(view.device)} ${local_probe_now()}')
			}
		}
		if !view.device {
			return
		}
	}
	view.started = true
	$if stream_trace ? {
		now := time.sys_mono_now()
		println('split start ${now} ${read}')
		if view.seek_fixture {
			println('splitseek start ${playback.generation} ${now} ${read}')
		}
	}
	playback.queue.set_running(true)
}

fn (mut view SplitVodView) update_seek_position(window &ui.Window, state SplitVodSnapshot, read i64) {
	selected := if point := view.playback.point { point.sample } else { split_seek_fixture_origin }
	position := if state.configured { state.origin + read } else { selected }
	selected_seconds := f64(selected - split_seek_fixture_origin) / stream_rate
	position_seconds := f64(position - split_seek_fixture_origin) / stream_rate
	label := '選択 ${selected_seconds:.3f} 秒 • 再生位置 ${position_seconds:.3f} 秒'
	if label != view.position_status {
		view.position_status = label
		mut status := window.get_or_panic[ui.Label]('split-seek-position')
		status.set_text(label)
	}
}
