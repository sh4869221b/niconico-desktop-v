module playback

fn test_explicit_backend_and_platform_default() {
	assert select_backend('')! == default_backend()
	if _ := select_backend('pure-v') {
		assert false, 'the removed decoder must never be selected'
	}
	if _ := select_backend('automatic') {
		assert false
	}
	$if windows && amd64 {
		assert default_backend() == .media_foundation
		assert select_backend('media-foundation')! == .media_foundation
	} $else {
		assert default_backend() == .unavailable
		if _ := select_backend('media-foundation') {
			assert false
		}
	}
}

fn test_factory_rejects_unsupported_sources_without_opening_a_session() {
	factory := NativeFactory{backend: .unavailable}
	if _ := factory.open(Source{kind: .authorized_relay}) {
		assert false
	}
	if _ := factory.open(Source{kind: .local_mp4}) {
		assert false
	}
	$if windows && amd64 {
		windows := NativeFactory{backend: .media_foundation}
		windows.accepts(.local_mp4)!
		windows.accepts(.authorized_relay)!
		if _ := windows.open(Source{kind: .local_split_hls}) {
			assert false, 'do not start a different backend for a local HLS source'
		}
		if _ := windows.open(Source{kind: .authorized_relay}) {
			assert false
		} else {
			assert err.msg().contains('ローカル中継がありません')
		}
	}
}

fn test_start_options_keep_the_default_and_explicit_zero_distinct() {
	legacy := Source{kind: .local_mp4}
	assert legacy.start.volume == 0.75
	assert !legacy.start.paused
	muted := Source{kind: .authorized_relay, start: StartOptions{volume: 0, paused: true}}
	assert muted.start.volume == 0
	assert muted.start.paused
}
