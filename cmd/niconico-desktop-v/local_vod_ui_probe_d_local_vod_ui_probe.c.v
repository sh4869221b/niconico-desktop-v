module main

import gg
import math
import os
import time
import ui

fn new_local_vod_ui_probe() &LocalVodUiProbe {
	path := os.getenv('NICO_LOCAL_VOD_UI_TRACE')
	if path == '' {
		return unsafe { nil }
	}
	file := os.create(path) or { panic(err) }
	mut probe := &LocalVodUiProbe{
		file:           file
		software_clock: os.getenv('NICO_LOCAL_VOD_UI_SOFTWARE_CLOCK') == '1'
		schedule_trace: os.getenv('NICO_D3D11_SCHEDULE_TRACE') == '1'
	}
	probe.log('probe_init')
	probe.file.flush()
	return probe
}

fn local_probe_now() u64 {
	$if windows {
		ticks := u64(0)
		freq := u64(0)
		C.QueryPerformanceCounter(voidptr(&ticks))
		C.QueryPerformanceFrequency(voidptr(&freq))
		return (ticks / freq) * 1_000_000_000 + (ticks % freq) * 1_000_000_000 / freq
	} $else {
		return time.sys_mono_now()
	}
}

fn (mut probe LocalVodUiProbe) log(line string) {
	probe.file.writeln(line) or { panic(err) }
}

fn (mut probe LocalVodUiProbe) opened() {
	probe.id = 0
	probe.committed = 0
	probe.draw_at = 0
	probe.previous_read = 0
	probe.active_draws = 0
	probe.multi_tick_draws = 0
	probe.draw_over_33ms = 0
	probe.max_draw_gap = 0
	probe.starved_draws = 0
	probe.max_upload = 0
	probe.log('opened ${local_probe_now()}')
	probe.file.flush()
}

fn (mut probe LocalVodUiProbe) control(running bool, read i64) {
	probe.log('control ${int(running)} ${read} ${local_probe_now()}')
	probe.file.flush()
}

fn (mut probe LocalVodUiProbe) stage(stage string, read i64, written i64) {
	probe.log('stage ${read} ${written} ${local_probe_now()} ${stage}')
	probe.file.flush()
}

fn (mut probe LocalVodUiProbe) sample(window &ui.Window, read i64, written i64, pictures int) {
	if !probe.ready {
		field := window.get_or_panic[ui.TextBox]('local-master')
		open := window.get_or_panic[ui.Button]('local-open')
		pause := window.get_or_panic[ui.Button]('local-play')
		if field.width <= 0 || open.width <= 0 || pause.width <= 0 {
			return
		}
		scale := window.get_ui().gg.scale
		probe.log('ready ${field.x + field.width / 2} ${field.y + field.height / 2} ${open.x +
			open.width / 2} ${open.y + open.height / 2} ${pause.x + pause.width / 2} ${pause.y +
			pause.height / 2} ${scale}')
		probe.ready = true
	}
	if probe.id == 0 {
		probe.draw_marker(window.get_ui().gg)
	}
	now := local_probe_now()
	if now - probe.sampled >= 100_000_000 {
		probe.sampled = now
		probe.log('clock ${read} ${written} ${pictures} ${now}')
		probe.file.flush()
	}
}

fn (mut probe LocalVodUiProbe) picture(picture SplitVodPicture, origin i64, read i64) {
	if probe.schedule_trace {
		probe.max_upload = math.max(probe.max_upload, local_probe_now() - probe.upload_started)
	}
	probe.id = int((picture.at - origin) / (picture.end - picture.at)) + 1
	probe.at = picture.at
	probe.end = picture.end
	probe.origin = origin
	probe.read = read
}

// The barcode is outside the media canvas. The same graphics commit contains
// the canvas draw call and this marker, so a desktop sample can identify the
// frame even where the synthetic source repeats identical pixels.
fn (mut probe LocalVodUiProbe) draw_marker(ctx &gg.Context) {
	if probe.id != probe.committed {
		probe.painted = true
		probe.canvas_at = local_probe_now()
	}
	ctx.draw_rect_filled(12, 4, 6, 8, gg.magenta)
	for bit in 0 .. 11 {
		color := if probe.id & (1 << bit) == 0 { gg.black } else { gg.white }
		ctx.draw_rect_filled(f32(18 + bit * 6), 4, 6, 8, color)
	}
	ctx.draw_rect_filled(84, 4, 6, 8, gg.magenta)
}

fn (mut probe LocalVodUiProbe) before_draw() {
	// A subsequent on_draw means vlang/ui finished its previous frame
	// callback, including gg.end() and the Sokol graphics commit.
	if !probe.first_draw {
		probe.first_draw = true
		probe.log('probe_draw')
		probe.file.flush()
	}
	if probe.painted {
		probe.committed = probe.id
		probe.log('commit ${probe.id} ${probe.at} ${probe.end} ${probe.origin + probe.read} ${probe.canvas_at}')
		probe.painted = false
	}
}

fn (mut probe LocalVodUiProbe) set_schedule(mut graphics gg.Context) {
	$if windows && sokol_d3d11 ? {
		if probe.software_clock && os.getenv('NICO_D3D11_PRESENT_PACE_ONLY') == '1' {
			// Sokol already owns the initialized DXGI swap interval. This
			// changes only gg's additional frame budget in the probe.
			graphics.config = gg.Config{
				...graphics.config
				swap_interval: 0
			}
		}
	}
	probe.log('schedule_config ${graphics.config.swap_interval} ${graphics.window.swap_interval}')
}

fn (mut probe LocalVodUiProbe) draw_timing(read i64, starved bool) {
	now := local_probe_now()
	if probe.draw_at != 0 && read > probe.previous_read {
		gap := now - probe.draw_at
		probe.active_draws++
		if read - probe.previous_read > stream_aac_frames {
			probe.multi_tick_draws++
		}
		if gap >= 33_333_334 {
			probe.draw_over_33ms++
		}
		probe.max_draw_gap = math.max(probe.max_draw_gap, gap)
	}
	if starved {
		probe.starved_draws++
	}
	probe.draw_at = now
	probe.previous_read = read
}

fn (mut probe LocalVodUiProbe) schedule_result(mut playback SplitVodPlayback) {
	playback.lock.lock()
	defer { playback.lock.unlock() }
	probe.log('schedule ${playback.expired_ready} ${playback.expired_late} ${probe.active_draws} ${probe.multi_tick_draws} ${probe.draw_over_33ms} ${probe.max_draw_gap} ${probe.starved_draws} ${probe.max_upload}')
}

fn (mut probe LocalVodUiProbe) start_clock(queue &StreamAudioQueue, epoch &StreamEpoch, generation u64) {
	probe.log('software_clock ${local_probe_now()}')
	probe.file.flush()
	probe.clock = spawn local_probe_software_clock(queue, epoch, generation)
}

fn local_probe_software_clock(queue &StreamAudioQueue, epoch &StreamEpoch, generation u64) {
	// A null sink used only by the diagnostic build. It consumes the same
	// bounded callback blocks on a separate monotonic clock, without WASAPI.
	mut block := []f32{len: 2 * stream_aac_frames}
	period := u64(stream_aac_frames) * 1_000_000_000 / stream_rate
	mut next := time.sys_mono_now()
	for {
		epoch.check(generation) or { return }
		now := time.sys_mono_now()
		if now >= next {
			queue.fill(block.data, stream_aac_frames, 2)
			next = if now - next >= period { now + period } else { next + period }
		}
		time.sleep(time.millisecond)
	}
}

fn (mut probe LocalVodUiProbe) join_clock() {
	if clock := probe.clock {
		clock.wait()
		probe.clock = none
	}
}

fn (mut probe LocalVodUiProbe) close() {
	probe.file.close()
}
