module librarymodel

import encoding.utf8
import niconico
import time

pub const saved_search_limit = 500
pub const bookmark_limit = 500
pub const watch_history_limit = 100

const max_name_bytes = 512
const max_query_bytes = 1024
const max_watched_at_ms = i64(253_402_300_799_999)

pub enum ErrorKind {
	invalid_input
	corrupt
	unsupported_version
	limit_exceeded
	busy
	io
}

pub struct LibraryError {
	Error
pub:
	kind ErrorKind
}

pub fn (e LibraryError) msg() string {
	return match e.kind {
		.invalid_input { 'Invalid library data' }
		.corrupt { 'The library file could not be decoded' }
		.unsupported_version { 'The library version is unsupported' }
		.limit_exceeded { 'The library size limit was reached' }
		.busy { 'The library is being updated' }
		.io { 'The library could not be accessed' }
	}
}

pub struct SearchKey {
pub:
	text      string                 @[required]
	mode      niconico.SearchMode    @[required]
	sort      niconico.SearchSort    @[required]
	direction niconico.SortDirection @[required]
}

pub struct SavedSearch {
pub:
	key  SearchKey @[required]
	name string
}

pub struct Bookmark {
pub:
	target niconico.Resource @[required]
	name   string
}

pub struct VideoVisit {
pub:
	video_id      string @[required]
	watched_at_ms i64    @[required]
	name          string
}

pub fn (visit VideoVisit) watched_at() time.Time {
	return time.unix_milli(visit.watched_at_ms)
}

pub struct Snapshot {
pub:
	searches  []SavedSearch
	bookmarks []Bookmark
	history   []VideoVisit
}

// last_viewed finds the stored visit for a canonical video ID.
pub fn (snapshot &Snapshot) last_viewed(video_id string) ?VideoVisit {
	for visit in snapshot.history {
		if visit.video_id == video_id {
			return visit
		}
	}
	return none
}

fn text_field(value string, max_bytes int) !string {
	if value.len > max_bytes || !utf8.validate_str(value) {
		return LibraryError{ kind: .invalid_input }
	}
	for character in value {
		if character < 32 || character == 127 {
			return LibraryError{ kind: .invalid_input }
		}
	}
	return value.trim_space()
}

fn (key SearchKey) normalized() !SearchKey {
	text := text_field(key.text, max_query_bytes)!
	if text == '' || key.sort == .recommended || (key.sort == .popular && key.direction != .descending)
		|| (key.mode == .exact_tag && key.sort != .popular && text.contains('"')) {
		return LibraryError{ kind: .invalid_input }
	}
	return SearchKey{ ...key, text: text }
}

// query returns the corresponding first-page search for the public client.
pub fn (key SearchKey) query() !niconico.SearchQuery {
	normalized := key.normalized()!
	return niconico.SearchQuery{
		text:      normalized.text
		mode:      normalized.mode
		sort:      normalized.sort
		direction: normalized.direction
	}
}

fn (search SavedSearch) normalized() !SavedSearch {
	return SavedSearch{
		key:  search.key.normalized()!
		name: text_field(search.name, max_name_bytes)!
	}
}

// parse_destination converts a single description token into an in-app route.
// Shared-link query and fragment data are discarded by the Niconico parser.
pub fn parse_destination(token string) !niconico.Resource {
	value := token.trim_space()
	for prefix in ['mylist/', 'user/', 'series/'] {
		if value.starts_with(prefix) {
			return niconico.parse_resource('https://www.nicovideo.jp/' + value) or {
				return LibraryError{ kind: .invalid_input }
			}
		}
	}
	return niconico.parse_resource(value) or { return LibraryError{ kind: .invalid_input } }
}

fn normalize_resource(target niconico.Resource) !niconico.Resource {
	url := target.url() or { return LibraryError{ kind: .invalid_input } }
	return parse_destination(url)
}

fn (bookmark Bookmark) normalized() !Bookmark {
	return Bookmark{
		target: normalize_resource(bookmark.target)!
		name:   text_field(bookmark.name, max_name_bytes)!
	}
}

fn (visit VideoVisit) normalized() !VideoVisit {
	video := normalize_resource(niconico.Resource{ kind: .video, id: visit.video_id })!
	if visit.watched_at_ms < 0 || visit.watched_at_ms > max_watched_at_ms {
		return LibraryError{ kind: .invalid_input }
	}
	return VideoVisit{
		video_id:      video.id
		watched_at_ms: visit.watched_at_ms
		name:          text_field(visit.name, max_name_bytes)!
	}
}

fn search_identity(key SearchKey) string {
	return '${key.mode}:${key.sort}:${key.direction}:${key.text}'
}

fn bookmark_identity(target niconico.Resource) string {
	return '${target.kind}:${target.id}'
}

fn label_or_previous(name string, previous string) string {
	return if name == '' { previous } else { name }
}
