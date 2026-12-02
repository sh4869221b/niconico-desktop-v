module app

pub enum Collection {
	search
	mylist
}

pub struct Session {
	catalog []Video
	mylist  []string
pub mut:
	collection Collection
	mode       SearchMode
	query      string
mut:
	search_results []Video
	results        []Video
	selected_id    string
	player_id      string
}

pub fn new_demo_session() Session {
	catalog := demo_catalog()
	mut session := Session{
		catalog: catalog
		mylist:  ['demo-002', 'demo-003']
	}
	session.search('', .keyword)
	return session
}

pub fn (mut s Session) search(input string, mode SearchMode) {
	s.mode = mode
	s.query = input.trim(' \t\r\n　')
	query := if mode == .keyword { s.query.to_lower() } else { s.query }
	s.search_results = s.catalog.filter(matches(it, query, mode))
	s.show(.search)
}

pub fn (mut s Session) show(collection Collection) {
	s.collection = collection
	s.results = match collection {
		.search { s.search_results }
		.mylist { s.catalog.filter(it.id in s.mylist) }
	}

	s.selected_id = if s.results.len > 0 { s.results[0].id } else { '' }
	s.close_player()
}

pub fn (s &Session) visible_videos() []Video {
	return s.results
}

pub fn (mut s Session) select_video(id string) bool {
	if !s.results.any(it.id == id) {
		return false
	}
	if s.selected_id != id {
		s.selected_id = id
		s.close_player()
	}
	return true
}

pub fn (s &Session) selected_video() ?Video {
	for video in s.results {
		if video.id == s.selected_id {
			return video
		}
	}
	return none
}

pub fn (mut s Session) open_player() bool {
	selected := s.selected_video() or { return false }
	s.player_id = selected.id
	return true
}

pub fn (s &Session) player_open() bool {
	return s.player_id != ''
}

pub fn (mut s Session) close_player() {
	s.player_id = ''
}
