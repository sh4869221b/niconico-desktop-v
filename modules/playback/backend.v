module playback

import niconico

pub enum Backend {
	unavailable
	media_foundation
}

pub fn default_backend() Backend {
	$if windows && amd64 {
		return .media_foundation
	} $else {
		return .unavailable
	}
}

pub fn select_backend(value string) !Backend {
	backend := match value {
		'' { default_backend() }
		'media-foundation' { Backend.media_foundation }
		else { return error('利用できる再生方式は media-foundation です。') }
	}
	if backend == .media_foundation {
		$if !(windows && amd64) {
			return error('Media Foundation は Windows x64 が必要です。')
		}
	}
	return backend
}

pub fn (backend Backend) cli_name() string {
	return if backend == .media_foundation { 'media-foundation' } else { '' }
}

// A factory supplies a session to the same presenter and comment clock.
pub enum SourceKind {
	local_mp4
	local_split_hls
	authorized_relay
}

pub interface Factory {
	name() string
	accepts(kind SourceKind) !
	open(source Source) !Session
}

// Initial audio and autoplay state must reach the engine before it gets a
// source. Applying either after open can expose the first audio buffer.
@[params]
pub struct StartOptions {
pub:
	volume f64 = 0.75
	paused bool
}

pub struct Source {
pub:
	kind  SourceKind
	path  string
	start StartOptions
	relay &niconico.StreamRelay = unsafe { nil }
}

pub struct NativeFactory {
pub:
	backend Backend
}

pub fn (factory NativeFactory) name() string {
	return match factory.backend {
		.media_foundation { 'Media Foundation' }
		.unavailable { '再生方式なし' }
	}
}

pub fn (factory NativeFactory) accepts(kind SourceKind) ! {
	$if windows && amd64 {
		if factory.backend != .media_foundation {
			return error('利用できる再生方式がありません。')
		}
		if kind == .local_split_hls {
			return error('media-foundation のローカル再生は MP4 専用です。')
		}
	} $else {
		return error('Media Foundation は Windows x64 が必要です。')
	}
}

pub fn (factory NativeFactory) open(source Source) !Session {
	factory.accepts(source.kind)!
	$if windows && amd64 {
		if source.kind == .authorized_relay {
			if source.relay == unsafe { nil } {
				return error('配信のローカル中継がありません。')
			}
			return open_foundation_relay(source.relay, source.start)
		}
		return open_foundation(source.path, source.start)
	} $else {
		return error('Media Foundation は Windows x64 が必要です。')
	}
}
