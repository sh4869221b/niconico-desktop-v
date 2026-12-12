module librarymodel

import niconico

fn sort_history(mut history []VideoVisit) {
	history.sort_with_compare(fn (left &VideoVisit, right &VideoVisit) int {
		if left.watched_at_ms != right.watched_at_ms {
			return if left.watched_at_ms > right.watched_at_ms { -1 } else { 1 }
		}
		return left.video_id.compare(right.video_id)
	})
}

pub fn (store Store) save_search(search SavedSearch) !Snapshot {
	normalized := search.normalized()!
	return store.update(fn [normalized] (mut doc Document) !bool {
		for i, current in doc.searches {
			if current.key == normalized.key {
				name := label_or_previous(normalized.name, current.name)
				if name == current.name {
					return false
				}
				doc.searches[i] = SavedSearch{ ...normalized, name: name }
				return true
			}
		}
		if doc.searches.len >= saved_search_limit {
			return LibraryError{ kind: .limit_exceeded }
		}
		doc.searches.prepend(normalized)
		return true
	})
}

pub fn (store Store) remove_search(key SearchKey) !Snapshot {
	normalized := key.normalized()!
	return store.update(fn [normalized] (mut doc Document) !bool {
		for i, search in doc.searches {
			if search.key == normalized {
				doc.searches.delete(i)
				return true
			}
		}
		return false
	})
}

pub fn (store Store) save_bookmark(bookmark Bookmark) !Snapshot {
	normalized := bookmark.normalized()!
	return store.update(fn [normalized] (mut doc Document) !bool {
		for i, current in doc.bookmarks {
			if current.target == normalized.target {
				name := label_or_previous(normalized.name, current.name)
				if name == current.name {
					return false
				}
				doc.bookmarks[i] = Bookmark{ ...normalized, name: name }
				return true
			}
		}
		if doc.bookmarks.len >= bookmark_limit {
			return LibraryError{ kind: .limit_exceeded }
		}
		doc.bookmarks.prepend(normalized)
		return true
	})
}

pub fn (store Store) remove_bookmark(target niconico.Resource) !Snapshot {
	normalized := normalize_resource(target)!
	return store.update(fn [normalized] (mut doc Document) !bool {
		for i, bookmark in doc.bookmarks {
			if bookmark.target == normalized {
				doc.bookmarks.delete(i)
				return true
			}
		}
		return false
	})
}

pub fn (store Store) record_visit(visit VideoVisit) !Snapshot {
	normalized := visit.normalized()!
	return store.update(fn [normalized] (mut doc Document) !bool {
		for i, current in doc.history {
			if current.video_id == normalized.video_id {
				if current.watched_at_ms > normalized.watched_at_ms {
					return false
				}
				name := label_or_previous(normalized.name, current.name)
				if current.watched_at_ms == normalized.watched_at_ms && current.name == name {
					return false
				}
				doc.history.delete(i)
				doc.history << VideoVisit{ ...normalized, name: name }
				sort_history(mut doc.history)
				return true
			}
		}
		doc.history << normalized
		sort_history(mut doc.history)
		if doc.history.len > watch_history_limit {
			doc.history.delete_last()
		}
		return true
	})
}

pub fn (store Store) remove_visit(video_id string) !Snapshot {
	target := normalize_resource(niconico.Resource{ kind: .video, id: video_id })!
	return store.update(fn [target] (mut doc Document) !bool {
		for i, visit in doc.history {
			if visit.video_id == target.id {
				doc.history.delete(i)
				return true
			}
		}
		return false
	})
}
