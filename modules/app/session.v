module app

pub enum Collection {
	search
	mylist
	resource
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
	query := input.trim(' \t\r\n　')
	comparable := if mode == .keyword { query.to_lower() } else { query }
	s.set_search_results(query, mode, s.catalog.filter(matches(it, comparable, mode)))
}

pub fn (mut s Session) set_search_results(query string, mode SearchMode, videos []Video) {
	s.query = query
	s.mode = mode
	s.search_results = videos
	s.show(.search)
}

pub fn (mut s Session) show(collection Collection) {
	s.collection = collection
	s.results = match collection {
		.search { s.search_results }
		.mylist { s.catalog.filter(it.id in s.mylist) }
		.resource { []Video{} }
	}

	s.selected_id = if s.results.len > 0 { s.results[0].id } else { '' }
}

pub fn (mut s Session) set_resource_results(videos []Video) {
	s.collection = .resource
	s.results = videos
	s.selected_id = if videos.len > 0 { videos[0].id } else { '' }
}

pub fn (s &Session) visible_videos() []Video {
	return s.results
}

pub fn (mut s Session) select_video(id string) bool {
	if !s.results.any(it.id == id) {
		return false
	}
	s.selected_id = id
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
