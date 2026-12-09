module main

import media

fn boundary_request(mut stream media.SplitVodStream, expected media.VodStreamNeed, budget int, newer_than u64) !media.VodStreamNeed {
	event := stream.pull(budget)!
	if event is media.VodStreamNeed {
		check(event.codec == .aac && event.segment == expected.segment
			&& event.generation == expected.generation && event.request_id > newer_than,
			'unexpected or reused AAC boundary request')!
		return event
	}
	return error('AAC boundary bootstrap made output before both fragments were validated')
}

fn require_boundary_error(mut stream media.SplitVodStream, need media.VodStreamNeed, data []u8, message string) ! {
	before := stream.stats()
	mut rejected := false
	stream.supply(need, data) or {
		check(err.msg().contains(message), 'unexpected AAC boundary error: ${err.msg()}')!
		rejected = true
	}
	check(rejected && stream.stats() == before, 'failed AAC boundary supply changed decoder state')!
}

fn exercise_boundary_recovery(root string, mut stream media.SplitVodStream, previous media.VodStreamNeed,
	initial media.VodStreamNeed, preroll []u8, budget int) !media.VodStreamNeed {
	target := read_resource(root, initial.segment.uri, '.m4s', max_segment_bytes)!
	state := stream.stats()
	for _ in 0 .. 3 {
		waiting := boundary_request(mut stream, previous, budget, 0)!
		check(waiting == previous && stream.stats() == state,
			'missing AAC predecessor advanced the stream')!
	}
	old_generation := media.VodStreamNeed{
		...previous
		generation: previous.generation - 1
	}
	check_rejected_delivery(mut stream, previous, old_generation, preroll, budget)!
	require_boundary_error(mut stream, previous, target, 'not contiguous with the target')!
	previous_retry := boundary_request(mut stream, previous, budget, previous.request_id)!
	check_rejected_delivery(mut stream, previous_retry, previous, preroll, budget)!
	stream.supply(previous_retry, preroll)!
	refetch := boundary_request(mut stream, initial, budget, previous_retry.request_id)!
	check_rejected_delivery(mut stream, refetch, initial, target, budget)!

	// Change the ignored major brand in the styp box without changing AAC or PTS.
	mut changed := target.clone()
	check(changed.len > 12 && changed[4..8].bytestr() == 'styp', 'invalid test fragment brand')!
	changed[8] ^= 1
	require_boundary_error(mut stream, refetch, changed, 'target changed between supplies')!
	recreated := boundary_request(mut stream, previous, budget, refetch.request_id)!
	check_rejected_delivery(mut stream, recreated, refetch, target, budget)!
	stream.supply(recreated, preroll)!
	retry_refetch := boundary_request(mut stream, initial, budget, recreated.request_id)!
	require_boundary_error(mut stream, retry_refetch, target[..target.len - 1],
		'target changed between supplies')!
	// A matching failure must have dropped the retained AU and requested
	// its source again. The caller returns this request to the normal loop.
	return boundary_request(mut stream, previous, budget, retry_refetch.request_id)
}
