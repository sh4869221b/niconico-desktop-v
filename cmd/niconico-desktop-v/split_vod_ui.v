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
}

fn run_split_vod_player(font_path string, port int) {
	mut view := &SplitVodView{
		playback: &SplitVodPlayback{
			port:     port
			epoch:    &StreamEpoch{
				value: split_vod_generation
			}
			queue:    new_stream_audio_queue()
			lock:     sync.new_mutex()
			pictures: []SplitVodPicture{cap: 12}
		}
		rgba:     []u8{len: stream_width * stream_height * 4, init: 255}
	}
	mut window := ui.window(
		title:           'Niconico Desktop V • 分離VOD検証'
		width:           840
		height:          610
		font_path:       font_path
		on_init:         view.init
		on_draw:         view.draw
		on_quit_request: view.close
		layout:          ui.column(
			margin_:  18
			spacing:  8
			widths:   ui.stretch
			heights:  [34.0, 27.0, 24.0, ui.stretch]
			children: [
				ui.label(text: '合成 fMP4 • 分離映像と音声', text_size: 22),
				ui.label(id: 'split-status', text: '準備中'),
				ui.label(
					text:      '先頭から再生 • 編集トリム・シーク未対応'
					text_size: 14
				),
				ui.canvas(id: 'split-video'),
			]
		)
	)
	window.ui.gg.ui_mode = false
	ui.run(window)
	view.close(window)
}

fn (mut view SplitVodView) init(window &ui.Window) {
	mut graphics := window.get_ui().gg
	view.texture = graphics.new_streaming_image(stream_width, stream_height, 4,
		min_filter: .nearest
		mag_filter: .nearest
	)
	view.playback.queue.set_gain(75)
	view.device = view.sink.start(view.playback.queue)
	if view.device {
		view.worker = spawn split_vod_worker(mut view.playback)
	}
}

fn (mut view SplitVodView) close(_ &ui.Window) {
	stdatomic.store_u64(&view.playback.epoch.value, 0)
	view.sink.stop()
	if worker := view.worker {
		worker.wait()
		$if stream_trace ? {
			println('split closed ${view.playback.queue.read_frames()}')
		}
		view.worker = none
	}
}

fn (mut view SplitVodView) draw(window &ui.Window) {
	mut playback := view.playback
	state := playback.snapshot()
	read := playback.queue.read_frames()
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
			graphics.update_pixel_data(view.texture, view.rgba.data)
			view.has_image = true
			view.visible_end = picture.end
			$if stream_trace ? {
				now := time.sys_mono_now()
				digest := sha256.sum(view.rgba).hex()
				println('split picture ${picture.at} ${picture.end} ${read} ${now} ${digest}')
			}
			playback.release()
		}
		if !view.started && written > 0 && (state.failure == '' || written >= split_vod_preroll) {
			view.started = true
			$if stream_trace ? {
				println('split start ${time.sys_mono_now()} ${read}')
			}
			playback.queue.set_running(true)
		}
	}
	if view.has_image && state.origin + read < view.visible_end {
		canvas := window.get_or_panic[ui.Canvas]('split-video')
		width := min_int(canvas.width, canvas.height * stream_width / stream_height)
		height := width * stream_height / stream_width
		if width > 0 && height > 0 {
			window.get_ui().gg.draw_image_by_id(f32(canvas.x + (canvas.width - width) / 2), f32(
				canvas.y + (canvas.height - height) / 2), f32(width), f32(height), view.texture)
		}
	}
	stage := if !view.device {
		'48 kHzステレオ音声を開始できません。'
	} else if state.failure != '' {
		'取得・復号エラー: ${state.failure}'
	} else if state.finished && read == written && playback.occupancy() == 0 {
		'再生完了'
	} else if !view.started || playback.queue.is_starved() {
		'バッファリング'
	} else {
		'再生中'
	}
	if view.stage != stage {
		view.stage = stage
		mut label := window.get_or_panic[ui.Label]('split-status')
		label.set_text(stage)
		$if stream_trace ? {
			println('split stage ${time.sys_mono_now()} ${read} ${stage}')
		}
	}
}
