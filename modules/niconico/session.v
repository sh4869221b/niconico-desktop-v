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

// AccountEvent is an event from the shell or an authorization-aware provider.
// Stream refresh and ordinary page navigation do not check the account.
pub enum AccountEvent {
	startup
	manual_recheck
	official_account_return
	initial_playback
	own_mylist
	other
}

pub enum AccountFailure {
	none
	session_expired
	forbidden
	insufficient_entitlement
	transport
	server
	stream_url_expired
}

pub enum AccountAction {
	none
	check_status
	clear_and_offer_signin
}

// account_action requires a provider-confirmed session expiry. A plain HTTP
// status cannot by itself establish that evidence.
pub fn account_action(event AccountEvent, failure AccountFailure, prior SessionStatus) AccountAction {
	if event in [.startup, .manual_recheck, .official_account_return] {
		return .check_status
	}
	if prior == .signed_in && failure == .session_expired && event in [.initial_playback, .own_mylist] {
		return .clear_and_offer_signin
	}
	return .none
}
