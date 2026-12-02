module app

fn test_lookup_outcomes_have_distinct_states() {
	mut request := RequestState{}
	for status in [LookupStatus.ready, .empty, .network_error, .unavailable, .access_denied, .failed] {
		generation := request.begin(100, 10)
		assert request.status == .loading
		assert request.complete(generation, 105, status)
		assert request.status == status
	}
}

fn test_lookup_ignores_superseded_results() {
	mut request := RequestState{}
	first := request.begin(100, 10)
	second := request.begin(102, 10)
	assert !request.complete(first, 103, .ready)
	assert request.status == .loading
	assert request.complete(second, 105, .empty)
	request.cancel()
	assert !request.complete(second, 106, .ready)
	assert request.status == .idle
}

fn test_lookup_timeout_discards_late_responses() {
	mut request := RequestState{}
	first := request.begin(100, 10)
	request.expire(110)
	assert request.status == .timeout
	assert !request.complete(first, 111, .ready)
	second := request.begin(200, 10)
	assert !request.complete(second, 210, .network_error)
	assert request.status == .timeout
}
