module playback

pub enum Backend {
	media_foundation
	pure_v
}

pub fn default_backend() Backend {
	$if windows && amd64 {
		return .media_foundation
	} $else {
		return .pure_v
	}
}

pub fn select_backend(value string) !Backend {
	backend := match value {
		'' { default_backend() }
		'media-foundation' { Backend.media_foundation }
		'pure-v' { Backend.pure_v }
		else { return error('再生方式には media-foundation または pure-v を指定してください。') }
	}
	if backend == .media_foundation {
		$if !(windows && amd64) {
			return error('Media Foundation は Windows x64 が必要です。')
		}
	}
	return backend
}
