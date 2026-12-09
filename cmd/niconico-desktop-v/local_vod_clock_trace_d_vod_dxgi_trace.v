module main

import sync.stdatomic
import time

fn local_vod_compare_clock(queue &StreamAudioQueue, epoch &StreamEpoch, generation u64,
	mut trace LocalVodClockTrace) {
	mut block := []f32{len: 2 * stream_aac_frames}
	period := u64(stream_aac_frames) * 1_000_000_000 / stream_rate
	mut next := time.sys_mono_now()
	mut previous_active := u64(0)
	mut eligible_ns := u64(0)
	mut remainder := u64(0)
	for {
		epoch.check(generation) or { return }
		now := time.sys_mono_now()
		mut requested := 0
		if trace.elapsed {
			if stdatomic.load_u64(&queue.running) == 0 {
				previous_active = 0
				remainder = 0
			} else {
				if previous_active != 0 {
					elapsed := now - previous_active
					eligible_ns += elapsed
					credit := elapsed * stream_rate + remainder
					due := credit / 1_000_000_000
					remainder = credit % 1_000_000_000
					// Discard whole-sample credit beyond one callback or
					// short of available PCM. Do not catch up ahead of time.
					requested = if due > stream_aac_frames { stream_aac_frames } else { int(due) }
				}
				previous_active = now
			}
		} else if now >= next {
			requested = stream_aac_frames
		}
		if requested > 0 {
			n := queue.fill(block.data, requested, 2)
			if !trace.elapsed {
				next = if now - next >= period { now + period } else { next + period }
			}
			if n > 0 && trace.ticks.len < trace.ticks.cap {
				trace.ticks << LocalVodClockTick{now, queue.read_frames(), n, eligible_ns}
			}
		}
		time.sleep(time.millisecond)
	}
}

fn (mut trace LocalVodClockTrace) draw(read i64) {
	if trace.started && trace.draws.len < trace.draws.cap {
		trace.draws << LocalVodClockDraw{time.sys_mono_now(), read}
	}
}

fn (mut probe LocalVodUiProbe) dump_clock_trace() {
	trace := probe.clock_trace
	for tick in trace.ticks {
		probe.log('clock_tick ${tick.at} ${tick.read} ${tick.frames} ${tick.eligible_ns}')
	}
	for draw in trace.draws {
		probe.log('clock_draw ${draw.at} ${draw.read}')
	}
}
