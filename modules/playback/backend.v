module playback

import localvod
import niconico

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

// A factory supplies a session to the same presenter and comment clock.
// The legacy pure-V split-HLS player keeps its existing UI and source boundary.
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

pub struct Source {
pub:
	kind  SourceKind
	path  string
	relay &niconico.StreamRelay = unsafe { nil }
}

pub struct NativeFactory {
pub:
	backend Backend
}

pub fn (factory NativeFactory) name() string {
	return match factory.backend {
		.media_foundation { 'Media Foundation' }
		.pure_v { 'pure-v' }
	}
}

pub fn (factory NativeFactory) accepts(kind SourceKind) ! {
	if factory.backend == .pure_v {
		if kind == .authorized_relay {
			return error('pure-v はニコニコ配信に対応していません。Windows x64 では media-foundation を選択してください。')
		}
		if kind != .local_split_hls || !localvod.supported() {
			return error('pure-v は対応 OS 上のローカル分離 HLS 専用です。')
		}
		return
	}
	$if windows && amd64 {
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
		if factory.backend == .media_foundation {
			if source.kind == .authorized_relay {
				if source.relay == unsafe { nil } {
					return error('配信のローカル中継がありません。')
				}
				return open_foundation_relay(source.relay)
			}
			return open_foundation(source.path)
		}
	}
	return error('pure-v のローカル HLS は専用プレイヤーから開いてください。')
}
