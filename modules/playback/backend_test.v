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
