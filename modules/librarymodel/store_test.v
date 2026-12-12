module librarymodel

import niconico
import os
import rand

fn fixture_directory() string {
	return os.join_path(os.temp_dir(), 'v-library-fixture-${rand.uuid_v4()}', '合成 データ')
}

fn test_save_and_restore_without_overwriting_other_sections() {
	dir := fixture_directory()
	defer { os.rmdir_all(os.dir(dir)) or {} }
	store := open_store(dir)!
	empty := store.load()!
	assert empty.searches.len == 0 && empty.bookmarks.len == 0 && empty.history.len == 0
	assert !os.exists(os.join_path(dir, file_name))

	keyword := SearchKey{ text: '  合成 &+%  ', mode: .keyword, sort: .views, direction: .ascending }
	tag := SearchKey{ ...keyword, mode: .exact_tag }
	newest := SearchKey{ ...keyword, sort: .posted_at, direction: .descending }
	for key in [keyword, tag, newest] {
		store.save_search(SavedSearch{ key: key, name: '表示名' })!
	}
	store.save_search(SavedSearch{ key: keyword, name: '更新名: "引用"' })!
	store.save_search(SavedSearch{ key: keyword })!

	mylist := parse_destination('mylist/987650001')!
	publisher := parse_destination('user/987650001')!
	series := parse_destination('series/987650001')!
	other_mylist := parse_destination('mylist/987650002')!
	for target in [mylist, publisher, series, other_mylist] {
		store.save_bookmark(Bookmark{ target: target, name: '共通名' })!
	}
	alias := parse_destination('https://sp.nicovideo.jp/user/987650009/mylist/987650001?fixture=yes#ignored')!
	store.save_bookmark(Bookmark{ target: alias, name: '更新名' })!
	store.save_bookmark(Bookmark{ target: mylist })!

	store.record_visit(VideoVisit{ video_id: 'sm987650001', watched_at_ms: 1_700_000_000_123, name: '合成動画' })!
	store.record_visit(VideoVisit{ video_id: 'so987650001', watched_at_ms: 1_700_000_000_321 })!
	store.record_visit(VideoVisit{ video_id: 'sm987650001', watched_at_ms: 1_700_000_000_000, name: '古い表示名' })!
	store.record_visit(VideoVisit{ video_id: 'sm987650001', watched_at_ms: 1_700_000_000_345 })!

	reopened := open_store(dir)!
	snapshot := reopened.load()!
	assert snapshot.searches.len == 3
	assert snapshot.searches[2].name == '更新名: "引用"'
	assert snapshot.searches[2].key.text == '合成 &+%'
	assert snapshot.searches[2].key.query()!.direction == .ascending
	assert snapshot.searches[1].key.mode == .exact_tag
	assert snapshot.searches[0].key.sort == .posted_at
	assert snapshot.bookmarks.len == 4
	assert snapshot.bookmarks[3].target == mylist && snapshot.bookmarks[3].name == '更新名'
	assert snapshot.bookmarks[0].target == other_mylist && snapshot.bookmarks[0].name == '共通名'
	assert snapshot.history.len == 2
	last := snapshot.last_viewed('sm987650001')?
	assert last.name == '合成動画'
	assert last.watched_at().unix_milli() == 1_700_000_000_345
	assert snapshot.history[0] == last

	reopened.remove_search(keyword)!
	reopened.remove_bookmark(mylist)!
	reopened.remove_visit('sm987650001')!
	after := store.load()!
	assert after.searches.len == 2 && after.bookmarks.len == 3 && after.history.len == 1
	assert after.last_viewed('sm987650001') == none
	assert after.last_viewed('so987650001') != none
}

fn test_corrupt_unsupported_or_ambiguous_documents_keep_original_bytes() {
	dir := fixture_directory()
	defer { os.rmdir_all(os.dir(dir)) or {} }
	store := open_store(dir)!
	path := os.join_path(dir, file_name)
	target := parse_destination('mylist/987650001')!
	visit := '{"video_id":"sm987650001","watched_at_ms":42,"name":"合成"}'
	for body, kind in {
		'{"version":1,"history":[fixture-private':                                                                              ErrorKind.corrupt
		'{"version":1,"searches":[],"bookmarks":[]}':                                                                           .corrupt
		'{"version":1,"searches":[],"bookmarks":[],"history":[{"video_id":"sm987650001"}]}':                                    .corrupt
		'{"version":1,"searches":[],"bookmarks":[],"history":[{"video_id":"sm987650001","watched_at_ms":42.3}]}':               .corrupt
		'{"version":2,"future_data":[]}':                                                                                       .unsupported_version
		'{"version":1.5,"searches":[],"bookmarks":[],"history":[]}':                                                            .unsupported_version
		'{"version":1,"searches":[],"bookmarks":[],"history":[],"unknown":"preserve"}':                                         .corrupt
		'{"version":1,"searches":[],"bookmarks":[],"history":[],"history":[]}':                                                 .corrupt
		r'{"version":1,"searches":[],"bookmarks":[],"history":[],"hi\u0073tory":[]}':                                           .corrupt
		'{"version":1,"searches":[],"bookmarks":[{"target":{"id":"sm987650001"}}],"history":[]}':                               .corrupt
		'{"version":1,"searches":[],"bookmarks":[{"target":{"kind":"video","id":"sm987650001","unknown":1}}],"history":[]}':    .corrupt
		'{"version":1,"searches":[],"bookmarks":[],"history":[${visit},${visit}]}':                                             .corrupt
		'{"version":1,"searches":[],"bookmarks":[],"history":[{"video_id":"sm987650001","watched_at_ms":253402300799998.99}]}': .corrupt
		'null':                                                                                                                 .corrupt
		'':                                                                                                                     .corrupt
	} {
		os.write_file(path, body)!
		if _ := store.load() {
			assert false, 'invalid synthetic document was accepted: ${body}'
		} else {
			assert err is LibraryError && err.kind == kind, body
			assert !err.msg().contains('fixture-private')
		}
		if _ := store.save_bookmark(Bookmark{ target: target }) {
			assert false, 'update replaced an unreadable file'
		} else {
			assert err is LibraryError && err.kind == kind
		}
		assert os.read_file(path)! == body
	}
}

fn test_document_nesting_is_bounded_before_decode() {
	dir := fixture_directory()
	defer { os.rmdir_all(os.dir(dir)) or {} }
	store := open_store(dir)!
	path := os.join_path(dir, file_name)
	deep := '['.repeat(max_document_depth + 1) + '0' + ']'.repeat(max_document_depth + 1)
	body := '{"version":1,"searches":[],"bookmarks":[],"history":${deep}}'
	os.write_file(path, body)!
	if _ := store.load() {
		assert false, 'overly nested fixture document was accepted'
	} else {
		assert err is LibraryError && err.kind == .corrupt
	}
	assert os.read_file(path)! == body
}

fn test_oversized_library_is_left_in_place() {
	dir := fixture_directory()
	defer { os.rmdir_all(os.dir(dir)) or {} }
	store := open_store(dir)!
	path := os.join_path(dir, file_name)
	os.write_file(path, ' '.repeat(max_file_bytes + 1))!
	if _ := store.record_visit(VideoVisit{ video_id: 'sm987650001', watched_at_ms: 0 }) {
		assert false, 'oversized document was replaced'
	} else {
		assert err is LibraryError && err.kind == .limit_exceeded
	}
	assert os.file_size(path) == max_file_bytes + 1
}

fn test_history_limit_is_most_recent_without_evicting_bookmarks() {
	dir := fixture_directory()
	defer { os.rmdir_all(os.dir(dir)) or {} }
	store := open_store(dir)!
	history := []VideoVisit{len: watch_history_limit, init: VideoVisit{
		video_id:      'sm${987650001 + index}'
		watched_at_ms: i64(index)
	}}
	bookmark := Bookmark{ target: parse_destination('series/987650001')!, name: '合成シリーズ' }
	store.publish(Document{ version: current_version, searches: [], bookmarks: [bookmark], history: history })!
	after := store.record_visit(VideoVisit{ video_id: 'sm987651001', watched_at_ms: 100 })!
	assert after.history.len == watch_history_limit
	assert after.history[0].video_id == 'sm987651001'
	assert after.last_viewed('sm987650001') == none
	assert after.bookmarks == [bookmark]
	assert store.load()!.history == after.history
}

fn test_exclusive_tmp_and_native_replace_preserve_old_files_on_failure() {
	dir := fixture_directory()
	defer { os.rmdir_all(os.dir(dir)) or {} }
	store := open_store(dir)!
	store.record_visit(VideoVisit{ video_id: 'sm987650001', watched_at_ms: 1 })!
	path := os.join_path(dir, file_name)
	before := os.read_file(path)!
	temp := os.join_path(dir, '一時 ファイル.tmp')
	if _ := replace_file(temp, path) {
		assert false, 'missing temporary file was accepted'
	}
	assert os.read_file(path)! == before
	write_temporary(temp, 'fixture-original')!
	if _ := write_temporary(temp, 'fixture-overwrite') {
		assert false, 'an existing temporary file was overwritten'
	}
	assert os.read_file(temp)! == 'fixture-original'
	assert os.read_file(path)! == before
	replace_file(temp, path)!
	assert !os.exists(temp)
	assert os.read_file(path)! == 'fixture-original'
}

fn save_parallel(dir string, index int) bool {
	store := open_store(dir) or { return false }
	store.save_bookmark(Bookmark{
		target: niconico.Resource{ kind: .mylist, id: (987650001 + index).str() }
		name:   '同じ表示名'
	}) or { return false }
	return true
}

fn test_concurrent_stores_preserve_independent_updates() {
	dir := fixture_directory()
	defer { os.rmdir_all(os.dir(dir)) or {} }
	store := open_store(dir)!
	mut workers := []thread bool{}
	for i in 0 .. 12 {
		workers << spawn save_parallel(dir, i)
	}
	for worker in workers {
		assert worker.wait()
	}
	reopened := store.load()!
	assert reopened.bookmarks.len == 12
	assert reopened.bookmarks.all(it.name == '同じ表示名')
	assert os.ls(dir)!.sorted() == [lock_name, file_name]
}

fn test_guard_is_exclusive_and_remains_on_disk_after_release() {
	dir := fixture_directory()
	defer { os.rmdir_all(os.dir(dir)) or {} }
	store := open_store(dir)!
	lock_path := os.join_path(store.directory, lock_name)
	guard := try_lock(lock_path)!
	if other := try_lock(lock_path) {
		other.release()
		guard.release()
		assert false, 'two writers acquired the same lock'
	} else {
		assert err is LibraryError && err.kind == .busy
	}
	guard.release()
	assert os.exists(lock_path)
	_ := store.load()!
	assert os.exists(lock_path)
}

fn test_windows_sharing_failure_keeps_previous_data() {
	$if windows {
		dir := fixture_directory()
		defer { os.rmdir_all(os.dir(dir)) or {} }
		store := open_store(dir)!
		store.record_visit(VideoVisit{ video_id: 'sm987650001', watched_at_ms: 1 })!
		path := os.join_path(dir, file_name)
		before := os.read_file(path)!
		wide := path.to_wide()
		defer { unsafe { free(wide) } }
		handle := C.CreateFileW(wide, C.GENERIC_READ, C.FILE_SHARE_READ, unsafe { nil },
			C.OPEN_EXISTING, C.FILE_ATTRIBUTE_NORMAL, unsafe { nil })
		assert handle != voidptr(-1)
		defer { C.CloseHandle(handle) }

		if _ := store.record_visit(VideoVisit{ video_id: 'sm987650001', watched_at_ms: 2 }) {
			assert false, 'replacement succeeded while the original handle blocked deletion'
		} else {
			assert err is LibraryError && err.kind == .io
		}
		assert os.read_file(path)! == before
		assert os.ls(dir)!.sorted() == [lock_name, file_name]
	}
}
