module app

pub enum LookupStatus {
	idle
	loading
	ready
	empty
	timeout
	network_error
	unavailable
	access_denied
	rate_limited
	unsupported
	failed
}

pub struct RequestState {
pub mut:
	status LookupStatus
mut:
	generation u64
	deadline   u64
}

pub fn (mut request RequestState) begin(now u64, timeout u64) u64 {
	request.generation++
	request.status = .loading
	request.deadline = now + timeout
	return request.generation
}

pub fn (mut request RequestState) cancel() {
	request.status = .idle
}

pub fn (mut request RequestState) expire(now u64) {
	if request.status == .loading && now >= request.deadline {
		request.status = .timeout
	}
}

pub fn (mut request RequestState) complete(generation u64, finished u64, status LookupStatus) bool {
	if generation != request.generation || request.status != .loading {
		return false
	}
	request.expire(finished)
	if request.status == .timeout {
		return false
	}
	request.status = status
	return true
}
