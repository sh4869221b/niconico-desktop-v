module playback

fn test_explicit_backend_and_platform_default() {
	assert select_backend('')! == default_backend()
	assert select_backend('pure-v')! == .pure_v
	if _ := select_backend('automatic') {
		assert false
	}
	$if windows && amd64 {
		assert default_backend() == .media_foundation
		assert select_backend('media-foundation')! == .media_foundation
	} $else {
		assert default_backend() == .pure_v
		if _ := select_backend('media-foundation') {
			assert false
		}
	}
}

fn test_factory_rejects_unsupported_sources_without_opening_a_session() {
	factory := NativeFactory{backend: .pure_v}
	if _ := factory.open(Source{kind: .authorized_relay}) {
		assert false
	} else {
		assert err.msg().contains('ニコニコ配信に対応していません')
	}
	if _ := factory.open(Source{kind: .local_mp4}) {
		assert false
	}
	$if windows && amd64 {
		windows := NativeFactory{backend: .media_foundation}
		windows.accepts(.local_mp4)!
		windows.accepts(.authorized_relay)!
		if _ := windows.open(Source{kind: .authorized_relay}) {
			assert false
		} else {
			assert err.msg().contains('ローカル中継がありません')
		}
	}
}
