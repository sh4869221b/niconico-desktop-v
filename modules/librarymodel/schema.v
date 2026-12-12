module librarymodel

import x.json2

fn require_object(value json2.Any) !map[string]json2.Any {
	if value is map[string]json2.Any {
		return value
	}
	return LibraryError{ kind: .corrupt }
}

fn check_keys(object map[string]json2.Any, required []string, optional []string) !int {
	for key in required {
		if key !in object {
			return LibraryError{ kind: .corrupt }
		}
	}
	for key, _ in object {
		if key !in required && key !in optional {
			return LibraryError{ kind: .corrupt }
		}
	}
	return object.len
}

const max_document_depth = 16

// Bound the recursive decoder before parsing. Count object members before
// duplicate keys can be lost and note whether numbers are plain integers.
fn json_document_shape(data string) !(int, bool) {
	mut count := 0
	mut depth := 0
	mut quoted := false
	mut escaped := false
	mut digits := false
	mut integers := true
	for b in data {
		if escaped {
			escaped = false
		} else if quoted && b == `\\` {
			escaped = true
		} else if b == `"` {
			quoted = !quoted
		} else if !quoted {
			if b == `:` {
				count++
			}
			if b in [`{`, `[`] {
				depth++
				if depth > max_document_depth {
					return LibraryError{ kind: .corrupt }
				}
			} else if b in [`}`, `]`] {
				depth--
				if depth < 0 {
					return LibraryError{ kind: .corrupt }
				}
			}
			if b >= `0` && b <= `9` {
				digits = true
			} else {
				if b == `-` || (digits && b in [`.`, `e`, `E`]) {
					integers = false
				}
				digits = false
			}
		}
	}
	return count, integers
}

fn check_document_schema(data string) ! {
	member_count, integers := json_document_shape(data)!
	raw := json2.decode[json2.Any](data, strict: true) or {
		return LibraryError{ kind: .corrupt }
	}
	root := require_object(raw)!
	version := root['version'] or { return LibraryError{ kind: .corrupt } }
	checked_version := match version {
		f64 { version }
		else { return LibraryError{ kind: .unsupported_version } }
	}
	if checked_version != f64(current_version) {
		return LibraryError{ kind: .unsupported_version }
	}
	mut keys := check_keys(root, ['version', 'searches', 'bookmarks', 'history'], [])!
	for field, limit in {
		'searches':  saved_search_limit
		'bookmarks': bookmark_limit
		'history':   watch_history_limit
	} {
		value := root[field] or { return LibraryError{ kind: .corrupt } }
		if value is []json2.Any {
			if value.len > limit {
				return LibraryError{ kind: .limit_exceeded }
			}
			keys += check_rows(field, value)!
		} else {
			return LibraryError{ kind: .corrupt }
		}
	}
	if member_count != keys || !integers {
		return LibraryError{ kind: .corrupt }
	}
}

fn check_rows(field string, rows []json2.Any) !int {
	mut keys := 0
	for row in rows {
		object := require_object(row)!
		match field {
			'searches' {
				keys += check_keys(object, ['key'], ['name'])!
				keys += check_keys(require_object(object['key'] or { json2.null })!, [
					'text',
					'mode',
					'sort',
					'direction',
				], [])!
			}
			'bookmarks' {
				keys += check_keys(object, ['target'], ['name'])!
				keys += check_keys(require_object(object['target'] or { json2.null })!, [
					'kind',
					'id',
				], [])!
			}
			else {
				keys += check_keys(object, ['video_id', 'watched_at_ms'], ['name'])!
			}
		}
	}
	return keys
}
