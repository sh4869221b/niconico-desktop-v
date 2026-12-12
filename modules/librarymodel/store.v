module librarymodel

import crypto.rand
import encoding.utf8
import x.json2
import os
import time

const file_name = 'library.json'
const lock_name = '.library.lock'
const current_version = 1
const max_file_bytes = 2 * 1024 * 1024

pub struct Store {
	directory string
}

struct Document {
	version int @[required]
mut:
	searches  []SavedSearch @[required]
	bookmarks []Bookmark    @[required]
	history   []VideoVisit  @[required]
}

fn (doc &Document) snapshot() Snapshot {
	return Snapshot{ searches: doc.searches, bookmarks: doc.bookmarks, history: doc.history }
}

// default_directory returns the app's per-user local storage directory.
pub fn default_directory() !string {
	$if windows {
		local := os.getenv('LOCALAPPDATA')
		if local != '' {
			return storage_directory(os.join_path(local, 'NiconicoDesktopV'))
		}
		home := os.home_dir()
		return storage_directory(os.join_path(home, 'AppData', 'Local', 'NiconicoDesktopV'))
	} $else {
		xdg := os.getenv('XDG_DATA_HOME')
		if os.is_abs_path(xdg) {
			return storage_directory(os.join_path(xdg, 'niconico-desktop-v'))
		}
		home := os.home_dir()
		return storage_directory(os.join_path(home, '.local', 'share', 'niconico-desktop-v'))
	}
}

fn storage_directory(path string) !string {
	if path.contains('\x00') || !utf8.validate_str(path) || !os.is_abs_path(path) {
		return LibraryError{ kind: .invalid_input }
	}
	$if windows {
		return windows_directory(path)
	} $else {
		return os.norm_path(path)
	}
}

// open_store prepares a private directory. load restores its current snapshot.
pub fn open_store(directory string) !Store {
	path := storage_directory(directory)!
	os.mkdir_all(path, mode: 0o700) or { return LibraryError{ kind: .io } }
	return Store{ directory: path }
}

fn (store Store) acquire_lock() !StoreLock {
	if store.directory == '' {
		return LibraryError{ kind: .invalid_input }
	}
	path := os.join_path(store.directory, lock_name)
	for _ in 0 .. 100 {
		return try_lock(path) or {
			if err is LibraryError && err.kind == .busy {
				time.sleep(10 * time.millisecond)
				continue
			}
			return err
		}
	}
	return LibraryError{ kind: .busy }
}

// load restores a snapshot. An absent file yields an empty collection.
pub fn (store Store) load() !Snapshot {
	guard := store.acquire_lock()!
	defer { guard.release() }
	doc := store.read_document()!
	return doc.snapshot()
}

fn (store Store) read_document() !Document {
	data := store.read_bounded(file_name, '{"version":${current_version},"searches":[],"bookmarks":[],"history":[]}')!
	return decode_document(data)
}

fn (store Store) read_bounded(name string, absent string) !string {
	path := os.join_path(store.directory, name)
	if os.is_link(path) {
		return LibraryError{ kind: .io }
	}
	info := os.lstat(path) or {
		if absent_file_error(err) {
			return absent
		}
		return LibraryError{ kind: .io }
	}
	if info.get_filetype() != .regular {
		return LibraryError{ kind: .io }
	}
	if info.size > max_file_bytes {
		return LibraryError{ kind: .limit_exceeded }
	}
	mut file := os.open_file(path, 'rb') or { return LibraryError{ kind: .io } }
	defer { file.close() }
	mut data := []u8{cap: int(info.size)}
	mut buffer := []u8{len: 8192}
	for {
		n := file.read(mut buffer) or {
			if err is os.Eof {
				break
			}
			return LibraryError{ kind: .io }
		}
		if n == 0 {
			break
		}
		if data.len + n > max_file_bytes {
			return LibraryError{ kind: .limit_exceeded }
		}
		data << buffer[..n]
	}
	return data.bytestr()
}

fn decode_document(data string) !Document {
	if !utf8.validate_str(data) {
		return LibraryError{ kind: .corrupt }
	}
	check_document_schema(data)!
	mut doc := json2.decode[Document](data, strict: true) or {
		return LibraryError{ kind: .corrupt }
	}
	if doc.version != current_version {
		return LibraryError{ kind: .unsupported_version }
	}

	mut seen := map[string]bool{}
	for i, search in doc.searches {
		normalized := search.normalized() or { return LibraryError{ kind: .corrupt } }
		key := search_identity(normalized.key)
		if key in seen {
			return LibraryError{ kind: .corrupt }
		}
		seen[key] = true
		doc.searches[i] = normalized
	}
	seen.clear()
	for i, bookmark in doc.bookmarks {
		normalized := bookmark.normalized() or { return LibraryError{ kind: .corrupt } }
		key := bookmark_identity(normalized.target)
		if key in seen {
			return LibraryError{ kind: .corrupt }
		}
		seen[key] = true
		doc.bookmarks[i] = normalized
	}
	seen.clear()
	for i, visit in doc.history {
		normalized := visit.normalized() or { return LibraryError{ kind: .corrupt } }
		if normalized.video_id in seen {
			return LibraryError{ kind: .corrupt }
		}
		seen[normalized.video_id] = true
		doc.history[i] = normalized
	}
	sort_history(mut doc.history)
	return doc
}

fn (store Store) publish(doc Document) ! {
	store.publish_data(file_name, json2.encode(doc))!
}

fn (store Store) publish_data(name string, data string) ! {
	if data.len > max_file_bytes {
		return LibraryError{ kind: .limit_exceeded }
	}
	suffix := rand.bytes(12) or { return LibraryError{ kind: .io } }
	temp := os.join_path(store.directory, '.library-${suffix.hex()}.tmp')
	write_temporary(temp, data)!
	defer { os.rm(temp) or {} }
	replace_file(temp, os.join_path(store.directory, name))!
}

fn (store Store) update(change fn (mut Document) !bool) !Snapshot {
	guard := store.acquire_lock()!
	defer { guard.release() }
	mut doc := store.read_document()!
	if change(mut doc)! {
		store.publish(doc)!
	}
	return doc.snapshot()
}
