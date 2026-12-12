module localvod

const path_error = 'ローカル HLS は選択先内の明確な相対参照に限定されます。'

pub fn supported() bool {
	$if linux {
		return true
	} $else $if windows && amd64 {
		return true
	} $else {
		return false
	}
}

fn components(path string) ![]string {
	if path.len == 0 || path.len > 4095 {
		return error(path_error)
	}
	parts := path.split('/')
	for part in parts {
		if part.len == 0 || part.len > 255 || part in ['.', '..'] {
			return error(path_error)
		}
		for c in part {
			if c < 0x20 || c == 0x7f || c in [`\\`, `:`, `?`, `#`, `%`] {
				return error(path_error)
			}
		}
	}
	return parts
}

// Resolve relative to the declaring playlist within the pinned root. Validate
// before joining and never interpret a path as a URL or normalize traversal.
pub fn resolve(playlist string, uri string, extension string) !string {
	if !uri.ends_with(extension) {
		return error(path_error)
	}
	for part in components(uri)! {
		if part.starts_with('.') || part.ends_with('.') {
			return error(path_error)
		}
		for c in part {
			if !(c.is_alnum() && c < 0x80) && c !in [`-`, `_`, `.`] {
				return error(path_error)
			}
		}
	}
	dir := playlist.all_before_last('/')
	return if playlist.contains('/') { dir + '/' + uri } else { uri }
}

fn master_path(path string) !(string, string) {
	if !path.starts_with('/') || path.len > 4095 {
		return error('マスタープレイリストの絶対パスを指定してください。')
	}
	parts := components(path[1..])!
	name := resolve('', parts.last(), '.m3u8')!
	parent := path[..path.len - name.len - 1]
	root := if parent == '' { '/' } else { parent }
	return root, name
}

// Source is confined to one playback worker. The owner closes it after all
// reads finish. A closed source cannot be read or close a reused descriptor.
@[heap]
pub struct Source {
mut:
	fd       int = -1
	proc_fd  int = -1
	win_dirs []voidptr
	win_root string
pub:
	master string
}

pub fn open(path string) !&Source {
	$if linux {
		return open_linux(path)
	} $else $if windows && amd64 {
		return open_windows(path)
	} $else {
		return error('ローカル分離 HLS の安全なファイル読み込みは Linux と Windows x64 に対応します。')
	}
}

pub fn (src Source) read(path string, extension string, limit int) ![]u8 {
	$if linux {
		if src.fd < 0 || src.proc_fd < 0 || limit <= 0 || limit > 256 * 1024 {
			return error('ローカル素材の読み込み条件が無効です。')
		}
		return src.read_linux(resolve('', path, extension)!, limit)
	} $else $if windows && amd64 {
		if src.win_dirs.len == 0 || limit <= 0 || limit > 256 * 1024 {
			return error('ローカル素材の読み込み条件が無効です。')
		}
		return src.read_windows(resolve('', path, extension)!, limit)
	} $else {
		return error('ローカル分離 HLS の安全なファイル読み込みは Linux と Windows x64 に対応します。')
	}
}

pub fn (mut src Source) close() {
	$if linux {
		if src.fd >= 0 {
			C.close(src.fd)
			C.close(src.proc_fd)
			src.fd = -1
			src.proc_fd = -1
		}
	} $else $if windows && amd64 {
		close_win_dirs(src.win_dirs)
		src.win_dirs.clear()
	}
}
