module danmaku

$if danmaku_bench ? {
	import time
}

$if danmaku_bench ? {
	fn synthetic_batch(dense bool) string {
		mut rows := []string{cap: max_comments}
		commands := ['naka', 'ue', 'shita']
		for i in 0 .. max_comments {
			position := if dense { 1000 } else { (max_comments - i) * 123 }
			rows << '{"position_ms":${position},"user_key":"fixture-bench","text":"合成🙂","commands":["${commands[i % commands.len]}","small","blue"]}'
		}
		return '[' + rows.join(',') + ']'
	}
}

fn test_repeated_synthetic_performance() {
	$if danmaku_bench ? {
		spread_body := synthetic_batch(false)
		dense_body := synthetic_batch(true)
		for run in 1 .. 6 {
			mut watch := time.new_stopwatch()
			spread := decode_comments(spread_body)!
			decode_us := watch.elapsed().microseconds()
			assert spread.len() == max_comments
			mut player := new_player(spread)
			watch.restart()
			mut displayed := 0
			for step in 0 .. 20_000 {
				frame := player.seek((i64(step) * 9349) % (max_comments * 123))
				displayed += frame.active.len
			}
			seek_us := watch.elapsed().microseconds()
			assert displayed > 0

			mut dense := new_player(decode_comments(dense_body)!)
			assert dense.seek(1000).active.len == max_active_comments
			watch.restart()
			for _ in 0 .. 20 {
				dense.set_user_blocked('fixture-bench', true)!
				dense.set_user_blocked('fixture-bench', false)!
			}
			reindex_us := watch.elapsed().microseconds()

			dense.set_user_blocked('fixture-bench', true)!
			assert dense.list_count() == 0
			watch.restart()
			for step in 0 .. 20_000 {
				assert dense.seek(1000 + step % 4000).active.len == 0
			}
			blocked_seek_us := watch.elapsed().microseconds()
			println('run ${run}: decode/sort 10k ${decode_us} us | seek 20k ${seek_us} us | dense reindex 40 ${reindex_us} us | all-blocked seek 20k ${blocked_seek_us} us')
		}
	}
}
