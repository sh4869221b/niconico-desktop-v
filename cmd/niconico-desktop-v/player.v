module main

import gg
import json
import media
import os
import time
import ui

struct PlayerController {
mut:
	child &os.Process = unsafe { nil }
}

struct PlayerSelection {
	id      string
	title   string
	fixture bool
}

fn (mut controller PlayerController) is_open() bool {
	return controller.child != unsafe { nil } && controller.child.is_alive()
}

fn (mut controller PlayerController) open(id string, title string, fixture bool) ! {
	if id == '' { return error('再生する動画を選んでください。') }
	if !controller.is_open() {
		controller.close()
		$if !windows {
			// Closing the player while the library is writing must leave the library alive.
			os.signal_ignore(.pipe)
		}
		controller.child = os.new_process(os.executable())
		controller.child.set_args(['--player'])
		controller.child.set_redirect_stdio()
		controller.child.run()
		if controller.child.pid <= 0 || !controller.child.is_alive() {
			return error('プレイヤーを起動できません。')
		}
	}
	controller.child.stdin_write(json.encode(PlayerSelection{
		id:      id
		title:   title.limit(256)
		fixture: fixture
	}) + '\n')
}

fn (mut controller PlayerController) close() {
	if controller.child == unsafe { nil } { return }
	if controller.child.pid > 0 {
		if controller.child.is_alive() { controller.child.signal_term() }
		controller.child.wait()
	}
	$if windows {
		// V 0.5.2's Process.wait releases the process and thread handles.
		// Process.close only closes descriptors on POSIX. Release our pipe ends here.
		if controller.child.wdata != unsafe { nil } {
			mut pipes := unsafe { &os.WProcess(controller.child.wdata) }
			for handle in [pipes.child_stdin_write, pipes.child_stdout_read, pipes.child_stderr_read] {
				if handle != unsafe { nil } { C.CloseHandle(handle) }
			}
			pipes.child_stdin_write = unsafe { nil }
			pipes.child_stdout_read = unsafe { nil }
			pipes.child_stderr_read = unsafe { nil }
		}
	}
	controller.child.close()
	controller.child = unsafe { nil }
}

struct DecodeReady {
	generation u64
	clip       ?DemoClip
}

@[heap]
struct PlayerView {
	updates chan PlayerSelection
	decoded chan DecodeReady = chan DecodeReady{cap: 1}
mut:
	frame        media.VideoFrame
	pending      ?DemoRate
	generation   u64
	decoding     bool
	clip         ?DemoClip
	clock        time.StopWatch
	picture      int = -1
	display_time i64 = -1
	image        int
	audio        DemoAudio
	audio_status string
}

fn read_selections(updates chan PlayerSelection) {
	// Read the descriptor directly. A blocked libc getline holds stdin's FILE
	// lock and can prevent process exit when the player window closes.
	mut pending := ''
	for {
		chunk, count := os.fd_read(0, 4096)
		if count <= 0 { break
		 }
		pending += chunk
		for {
			end := pending.index('\n') or { break }
			line := pending[..end]
			pending = pending[end + 1..]
			item := json.decode(PlayerSelection, line) or { continue }
			if item.id != '' { updates <- item }
		}
	}
	updates <- PlayerSelection{}
}

fn run_player(font_path string) {
	mut view := &PlayerView{
		updates: chan PlayerSelection{cap: 8}
	}
	mut window := ui.window(
		title:            'Niconico Desktop V • プレイヤー'
		width:            640
		height:           400
		min_width:        480
		min_height:       340
		font_path:        font_path
		enable_dragndrop: false
		on_init:          view.init
		on_draw:          view.draw
		on_quit_request:  view.close_audio
		layout:           ui.column(
			margin_:  20
			spacing:  6
			widths:   ui.stretch
			heights:  [36.0, 32.0]
			children: [
				ui.label(id: 'player-title', clipping: true, text_size: 22),
				ui.label(id: 'player-status', clipping: true, text_size: 15),
			]
		)
	)
	// Poll the channel on the render thread, including while the player is unfocused.
	window.ui.gg.ui_mode = false
	spawn read_selections(view.updates)
	ui.run(window)
	view.close_audio(window)
}

fn (mut view PlayerView) init(window &ui.Window) {
	mut ctx := window.get_ui().gg
	view.image = ctx.new_streaming_image(demo_width, demo_height, 4,
		min_filter: .nearest
		mag_filter: .nearest
	)
}

fn (mut view PlayerView) close_audio(_ &ui.Window) {
	view.audio.stop()
}

fn (mut view PlayerView) draw(window &ui.Window) {
	select {
		item := <-view.updates {
			if item.id == '' {
				view.close_audio(window)
				window.ui.gg.quit()
				return
			}
			view.select_video(window, item)
		}
		else {}
	}
	select {
		result := <-view.decoded {
			view.decoding = false
			if result.generation == view.generation {
				if clip := result.clip {
					view.clip = clip
					view.audio_status = view.audio.start(clip)
					view.clock = time.new_stopwatch()
				} else {
					mut status := window.get_or_panic[ui.Label]('player-status')
					status.set_text('合成 HLS の復号に失敗しました。')
				}
			}
			view.start_decode()
		}
		else {}
	}
	if clip := view.clip {
		view.draw_clip(window, clip)
	} else {
		view.draw_still(window)
	}
}

fn (mut view PlayerView) select_video(window &ui.Window, item PlayerSelection) {
	view.audio.stop()
	view.generation++
	view.clip = none
	view.pending = none
	view.picture = -1
	view.display_time = -1
	view.frame = media.VideoFrame{}
	gg.set_window_title('プレイヤー • ${item.title}')
	mut heading := window.get_or_panic[ui.Label]('player-title')
	heading.set_text(item.title)
	mut status := window.get_or_panic[ui.Label]('player-status')
	if !item.fixture {
		status.set_text('一般動画の再生は未対応です。')
		return
	}
	match item.id {
		'demo-001' {
			video, audio := decode_player_demo() or {
				status.set_text('合成データの復号に失敗しました。')
				return
			}
			view.frame = video
			status.set_text('静止画テスト • 16×16 / 無音 ${audio.pcm.len} サンプル')
		}
		'demo-005', 'demo-006' {
			view.pending = if item.id == 'demo-005' { DemoRate.hz48000 } else { DemoRate.hz44100 }
			status.set_text('合成 HLS を復号中…')
			view.start_decode()
		}
		else {
			status.set_text('合成データ • この項目に再生用のサンプルはありません。')
		}
	}
}

fn (mut view PlayerView) start_decode() {
	if view.decoding {
		return
	}
	rate := view.pending or { return }
	view.pending = none
	view.decoding = true
	spawn decode_for_player(rate, view.generation, view.decoded)
}

fn decode_for_player(rate DemoRate, generation u64, result chan DecodeReady) {
	clip := decode_demo_clip(rate) or {
		result <- DecodeReady{
			generation: generation
		}
		return
	}
	result <- DecodeReady{
		generation: generation
		clip:       clip
	}
}

fn (mut view PlayerView) draw_clip(window &ui.Window, clip DemoClip) {
	elapsed := view.clock.elapsed().nanoseconds()
	view.audio.pump(elapsed, clip.duration_ns)
	now := if elapsed < clip.duration_ns { elapsed } else { clip.duration_ns }
	picture := display_index(clip.pictures, now, view.picture)
	mut graphics := window.get_ui().gg
	if picture != view.picture {
		view.picture = picture
		graphics.update_pixel_data(view.image, clip.pictures[picture].rgba.data)
	}
	if picture >= 0 {
		width, height := window.size()
		const_top := 108
		area := f32(min_int(width - 40, (height - const_top - 16) * demo_width / demo_height))
		if area > 0 {
			graphics.draw_image_by_id((width - area) / 2, const_top, area,
				area * demo_height / demo_width, view.image)
		}
	}
	if now != view.display_time {
		view.display_time = now
		mut status := window.get_or_panic[ui.Label]('player-status')
		stage := if elapsed >= clip.duration_ns { '再生完了' } else { '再生中' }
		status.set_text('${stage} ${f64(now) / ns_per_second:.2f} 秒 • フレーム ${picture + 1}/${clip.pictures.len} • ${clip.sample_rate} Hz • ${view.audio_status}')
	}
}

fn (view &PlayerView) draw_still(window &ui.Window) {
	// The original I_PCM test has neutral chroma.
	for y in 0 .. view.frame.height {
		for x in 0 .. view.frame.width {
			luma := int(view.frame.y[y * view.frame.width + x])
			gray := u8((luma - 16) * 255 / 219)
			window.ui.gg.draw_rect_filled(20 + x * 14, 108 + y * 14, 14, 14, gg.rgb(gray, gray,
				gray))
		}
	}
}

// A single Baseline I_PCM macroblock and one silent AAC-LC access unit.
fn decode_player_demo() !(media.VideoFrame, media.AudioFrame) {
	video := media.Track{
		id:        1
		codec:     .avc
		timescale: 90000
		config:    [u8(1), 66, 0, 10, 255, 225, 0, 6, 0x67, 0x42, 0, 0x0a, 0xda, 0x79, 1, 0, 4,
			0x68, 0xce, 0x3c, 0x80]
	}
	mut data := [u8(0), 0, 1, 0x86, 0x65, 0xb8, 0x4a, 0x0d, 0]
	for i in 0 .. 256 {
		data << u8(16 + (i / 16 + i % 16) * 219 / 30)
	}
	data << []u8{len: 128, init: 128}
	data << u8(0x80)
	frame := media.decode_avc(video, media.Sample{
		track_id:  1
		timescale: 90000
		sync:      true
		data:      data
	})!
	audio := media.Track{
		id:        2
		codec:     .aac
		timescale: 48000
		config:    [u8(0), 0, 0, 0, 3, 25, 0, 1, 0, 4, 17, 0x40, 0x15, 0, 0, 0, 0, 0, 0, 0, 0,
			0, 0, 0, 5, 2, 0x11, 0x88, 6, 1, 2]
	}
	pcm := media.decode_aac(audio, media.Sample{
		track_id:  2
		timescale: 48000
		data:      [
			u8(0),
			0xc8,
			0,
			7,
		]
	})!
	return frame, pcm
}
