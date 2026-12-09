module main

$if stream_perf ? {
	import crypto.sha256
}
import sync.stdatomic
import time
import ui

@[heap]
struct StreamPlayer {
	port  int
	epoch &StreamEpoch      = &StreamEpoch{}
	ready chan StreamResult = chan StreamResult{cap: 1}
mut:
	index          StreamIndex
	current        ?StreamSegment
	next           ?StreamSegment
	following      ?StreamSegment
	generation     u64 = 1
	in_flight      bool
	start_ns       i64
	start_frame    i64
	clock          DemoClock
	running        bool = true
	failure        string
	queue          &StreamAudioQueue = unsafe { nil }
	sink           StreamAudio
	device         bool
	high_pcm       int
	status         string
	perf           StreamRenderPerf
	rgba           []u8
	deadline       &UiDeadlineTrace = unsafe { nil }
	scalar_rgba    bool
	quiet_deadline bool
}

fn (mut player StreamPlayer) retire() {
	player.generation++
	stdatomic.store_u64(&player.epoch.value, player.generation)
	player.sink.stop()
	player.device = false
	player.queue = unsafe { nil }
	player.current = none
	player.next = none
	player.following = none
}

fn (mut player StreamPlayer) close() {
	player.retire()
	if player.in_flight {
		// A cancelled worker publishes once. Draining it also releases its buffers.
		_ := <-player.ready
		player.in_flight = false
	}
}

fn (mut player StreamPlayer) reset(position i64, running bool) {
	player.retire()
	player.start_ns = position
	player.clock = DemoClock{
		position_ns: position
	}
	player.running = running
	player.failure = ''
	player.status = ''
}

fn (player &StreamPlayer) tail_number() int {
	if following := player.following {
		return following.number
	}
	if next := player.next {
		return next.number
	}
	if current := player.current {
		return current.number
	}
	return -1
}

fn (player &StreamPlayer) position(now i64) i64 {
	if player.device {
		return presentation_ns(player.start_frame + player.queue.read_frames(), stream_rate)
	}
	position := player.clock.at(now)
	horizon := player.index.layout.boundary(player.tail_number() + 1)
	if player.current != none && position > horizon {
		return horizon
	}
	return position
}

fn (mut player StreamPlayer) set_running(running bool, now i64) {
	player.running = running
	position := player.position(now)
	player.clock.move_to(position, running && player.current != none, now)
	if player.queue != unsafe { nil } {
		player.queue.set_running(running)
	}
}

fn (mut player StreamPlayer) gain(volume int, muted bool) {
	if player.queue != unsafe { nil } {
		player.queue.set_gain(if muted { 0 } else { volume })
	}
}

fn (mut player StreamPlayer) poll(now i64, volume int, muted bool) i64 {
	select {
		result := <-player.ready {
			player.in_flight = false
			if result.generation == player.generation {
				if result.failure != '' {
					player.failure = result.failure
					player.set_running(false, now)
					$if stream_trace ? {
						println('stream error ${player.generation} ${result.failure}')
					}
				} else if index := result.index {
					player.index = index
				} else if segment := result.segment {
					$if stream_perf ? {
						println('stream perf-accept ${player.generation} ${segment.number} ${stream_perf_now()}')
					}
					$if stream_ui_deadline ? {
						if player.deadline != unsafe { nil } {
							player.deadline.tick.accept_start = stream_perf_now()
						}
					}
					player.accept(segment, now, volume, muted)
					$if stream_ui_deadline ? {
						if player.deadline != unsafe { nil } {
							player.deadline.tick.accept_end = stream_perf_now()
						}
					}
				}
			} else {
				$if stream_trace ? {
					println('stream stale ${result.generation}')
				}
			}
		}
		else {}
	}
	if !player.device && player.current != none {
		horizon := player.index.layout.boundary(player.tail_number() + 1)
		if player.clock.at(now) >= horizon {
			player.clock.move_to(horizon, false, now)
		}
	}
	position := player.position(i64(time.sys_mono_now()))
	for {
		next := player.next or { break }
		if position < player.index.layout.boundary(next.number) {
			break
		}
		player.current = next
		player.next = player.following
		player.following = none
	}
	// Reserve one presentation slot for the in-flight job or its result.
	if player.in_flight || player.failure != '' || player.following != none {
		return position
	}
	number := if player.index.count == 0 {
		-1
	} else if player.current == none {
		player.index.segment_at(player.start_ns)
	} else {
		player.tail_number() + 1
	}
	if number >= player.index.count {
		return position
	}
	player.in_flight = true
	spawn stream_worker(player.port, number, player.index, player.epoch, player.generation,
		player.ready)
	return position
}

fn (mut player StreamPlayer) accept(segment StreamSegment, now i64, volume int, muted bool) {
	mut queued := 0
	if player.current == none {
		mut queue := new_stream_audio_queue()
		// Represent the seek position in the same integral frame domain as audio.
		frame := stream_frame_at(player.start_ns)
		offset := int(frame - segment.number * player.index.layout.fragment_frames())
		player.start_frame = frame
		player.start_ns = presentation_ns(frame, stream_rate)
		if !queue.enqueue(segment.pcm, offset) {
			player.failure = 'invalid seek PCM offset'
			return
		}
		if segment.number == player.index.count - 1 {
			queue.finish_input()
		}
		queued = queue.queued_frames()
		player.queue = queue
		player.gain(volume, muted)
		player.device = player.sink.start(queue)
		if !player.device {
			player.queue = unsafe { nil }
		}
		player.current = StreamSegment{
			number:   segment.number
			pictures: segment.pictures
		}
		// Device setup may block briefly. Do not charge it to fallback playback.
		player.clock.move_to(player.start_ns, player.running, i64(time.sys_mono_now()))
		if player.device {
			player.queue.set_running(player.running)
		}
	} else {
		if player.device {
			if !player.queue.enqueue(segment.pcm, 0) {
				player.failure = 'PCM queue capacity exceeded'
				player.set_running(false, now)
				return
			}
			queued = player.queue.queued_frames()
			if segment.number == player.index.count - 1 {
				player.queue.finish_input()
			}
		} else if player.running && !player.clock.running {
			player.clock.move_to(player.clock.position_ns, true, now)
		}
		page := StreamSegment{
			number:   segment.number
			pictures: segment.pictures
		}
		if player.next == none {
			player.next = page
		} else {
			player.following = page
		}
	}
	if queued > player.high_pcm {
		player.high_pcm = queued
	}
	$if stream_trace ? {
		pictures := stream_picture_count * (1 + int(player.next != none) +
			int(player.following != none))
		println('stream ready ${player.generation} ${segment.number} ${pictures} ${player.high_pcm}')
	}
}

fn stream_picture_at(pictures []StreamPicture, position i64) int {
	mut index := -1
	for index + 1 < pictures.len && pictures[index + 1].pts_ns <= position {
		index++
	}
	if index >= 0 && position >= pictures[index].end_ns {
		return -1
	}
	return index
}

fn (mut view PlayerView) draw_stream(window &ui.Window) {
	mut player := view.stream
	draw_started := stream_perf_now()
	$if stream_ui_deadline ? {
		if player.deadline != unsafe { nil } {
			player.deadline.tick.app_start = draw_started
		}
	}
	now := i64(time.sys_mono_now())
	if view.scrubbing && !window.get_or_panic[ui.Slider]('player-seek').dragging {
		view.scrubbing = false
		player.reset(view.stream_seek_ns, view.resume_seek)
		view.picture = -1
	}
	$if stream_ui_deadline ? {
		if player.deadline != unsafe { nil } {
			player.deadline.tick.poll_start = stream_perf_now()
		}
	}
	mut position := player.poll(now, view.volume, view.muted)
	$if stream_ui_deadline ? {
		if player.deadline != unsafe { nil } {
			player.deadline.tick.poll_end = stream_perf_now()
		}
	}
	duration := player.index.duration()
	if position > duration {
		position = duration
	}
	ended := duration > 0 && position >= duration
	if current := player.current {
		// An explicit seek to EOF, and the legacy slideshow, show the last picture.
		picture_position := if ended
			&& (player.index.layout.timescale == 5 || player.start_ns == duration) {
			duration - 1
		} else {
			position
		}
		picture := stream_picture_at(current.pictures, picture_position)
		key := current.number * stream_picture_count + picture
		$if stream_ui_deadline ? {
			if player.deadline != unsafe { nil } {
				player.deadline.tick.page = current.number
				player.deadline.tick.chosen = if picture >= 0 { key } else { -1 }
			}
		}
		mut graphics := window.get_ui().gg
		if picture >= 0 && view.picture != key {
			view.picture = key
			// Only the UI writes this scratch. The pinned Sokol upload consumes
			// the source pixels before returning.
			if player.rgba.len == 0 {
				player.rgba = []u8{len: stream_width * stream_height * 4, init: 255}
			}
			convert_started := stream_perf_now()
			$if stream_ui_deadline ? {
				if player.scalar_rgba {
					fill_demo_rgba(current.pictures[picture].frame, mut player.rgba)
				} else {
					fill_stream_rgba(current.pictures[picture].frame, mut player.rgba)
				}
			} $else {
				fill_demo_rgba(current.pictures[picture].frame, mut player.rgba)
			}
			upload_started := stream_perf_now()
			graphics.update_pixel_data(view.image, player.rgba.data)
			$if stream_perf ? {
				upload_ended := stream_perf_now()
				println('stream perf-convert ${player.generation} ${current.number} ${picture} ${upload_started - convert_started}')
				digest := sha256.sum(player.rgba).hex()
				println('stream perf-frame ${player.generation} ${current.number} ${picture} ${upload_started} ${upload_ended} ${digest}')
				if player.index.layout.timescale != 5 {
					println('stream perf-cadence ${player.generation} ${current.number} ${picture} ${current.pictures[picture].pts_ns} ${position} ${upload_started}')
				}
				$if stream_ui_deadline ? {
					if player.deadline != unsafe { nil } {
						player.deadline.tick.uploaded = key
						player.deadline.tick.convert_start = convert_started
						player.deadline.tick.upload_start = upload_started
						player.deadline.tick.upload_end = upload_ended
						player.deadline.tick.hash_end = stream_perf_now()
					}
				}
			}
			$if stream_trace ? {
				println('stream picture ${player.generation} ${current.number} ${picture} ${position}')
			}
		}
		// A late fragment can hold the already displayed texture. An
		// expired picture is not newly uploaded during that hold.
		draw_video := $if stream_ui_deadline ? { !player.quiet_deadline } $else { true }
		if view.picture >= 0 && draw_video {
			rect := view.video_rect(window)
			if rect.width > 0 {
				$if stream_ui_deadline ? {
					if player.deadline != unsafe { nil } {
						player.deadline.tick.draw_start = stream_perf_now()
					}
				}
				graphics.draw_image_by_id(rect.x, rect.y, rect.width, rect.height, view.image)
				$if stream_ui_deadline ? {
					if player.deadline != unsafe { nil } {
						player.deadline.tick.draw_end = stream_perf_now()
					}
				}
			}
		}
	}
	stage := if player.failure != '' {
		'取得・復号エラー'
	} else if ended {
		'再生完了'
	} else if view.stopped {
		'停止中'
	} else if player.current == none || (player.running
		&& (if player.device { player.queue.is_starved() } else { !player.clock.running })) {
		'バッファリング'
	} else if player.running {
		'再生中'
	} else {
		'一時停止'
	}
	if player.status != stage {
		player.status = stage
		$if stream_trace ? {
			println('stream stage ${player.generation} ${position} ${stage}')
		}
	}
	output := if player.device { 'PCM 出力' } else { '映像のみ' }
	mut status := window.get_or_panic[ui.Label]('player-status')
	status.set_text('${stage} ${f64(position) / ns_per_second:.2f} 秒 / ${f64(duration) / ns_per_second:.2f} 秒 • ${output}')
	view.show_controls(window, duration > 0 || player.failure != '', player.running && !ended,
		ended)
	mut slider := window.get_or_panic[ui.Slider]('player-seek')
	if !slider.dragging && duration > 0 {
		slider.val = f32(f64(position) * slider.max / duration)
	}
	$if stream_perf ? {
		number := if current := player.current { current.number } else { -1 }
		player.perf.record(player.generation, number, draw_started)
	}
	$if stream_ui_deadline ? {
		if player.deadline != unsafe { nil } {
			player.deadline.tick.generation = player.generation
			player.deadline.tick.cursor_ns = position
			player.deadline.tick.app_end = stream_perf_now()
		}
	}
}
