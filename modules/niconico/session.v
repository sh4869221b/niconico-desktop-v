module niconico

pub enum SessionStatus {
	unavailable
	signed_out
	signed_in
}

// SessionBoundary exposes state to the UI. A future authorized provider owns
// its session transport internally and implements this interface.
pub interface SessionBoundary {
	status() SessionStatus
mut:
	clear()
}

struct DisabledSession {}

fn (s DisabledSession) status() SessionStatus {
	return .unavailable
}

fn (mut s DisabledSession) clear() {}

// new_session_boundary returns the inactive session provider.
pub fn new_session_boundary() SessionBoundary {
	return DisabledSession{}
}
