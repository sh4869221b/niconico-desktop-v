module niconico

fn test_account_check_requires_a_shell_event() {
	for event in [AccountEvent.startup, .manual_recheck, .official_account_return] {
		assert account_action(event, .none, .unavailable) == .check_status
	}
	assert account_action(.other, .none, .signed_in) == .none
	assert account_action(.other, .stream_url_expired, .signed_in) == .none
}

fn test_only_account_expiry_on_a_protected_entry_offers_signin() {
	for event in [AccountEvent.initial_playback, .own_mylist] {
		for failure in [AccountFailure.forbidden, .insufficient_entitlement, .transport,
			.server, .stream_url_expired, .none] {
			assert account_action(event, failure, .signed_in) == .none
		}
		assert account_action(event, .session_expired, .signed_in) == .clear_and_offer_signin
		assert account_action(event, .session_expired, .signed_out) == .none
		assert account_action(event, .session_expired, .unavailable) == .none
	}
	assert account_action(.other, .session_expired, .signed_in) == .none
}

fn test_account_switch_and_cancel_ignore_delayed_responses() {
	mut state := AccountState{}
	old := state.invalidate()
	assert state.apply(old, .signed_in)
	pending := state.invalidate()
	assert state.status == .unavailable
	assert !state.apply(old, .signed_in)
	returned := state.invalidate()
	assert !state.apply(pending, .signed_in)
	assert state.apply(returned, .signed_out)
	assert state.status == .signed_out
}
