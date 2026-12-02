module app

fn test_keyword_search_uses_title_description_and_partial_tags() {
	mut session := new_demo_session()
	assert session.visible_videos().len == 4

	session.search(' 　春　 ', .keyword)
	assert session.visible_videos().map(it.id) == ['demo-002']
	session.search('ピアノ', .keyword)
	assert session.visible_videos().map(it.id) == ['demo-001', 'demo-004']
	session.search('環境', .keyword)
	assert session.visible_videos().map(it.id) == ['demo-004']
}

fn test_tag_search_requires_a_complete_tag() {
	mut session := new_demo_session()
	session.search('音楽', .tag)
	assert session.visible_videos().map(it.id) == ['demo-001', 'demo-004']
	session.search('音', .tag)
	assert session.visible_videos().len == 0
	session.search('', .tag)
	assert session.visible_videos().len == 0
	assert !session.open_player()
}

fn test_mylist_preserves_the_previous_search() {
	mut session := new_demo_session()
	session.search('音楽', .tag)
	assert session.open_player()
	session.show(.mylist)
	assert session.visible_videos().map(it.id) == ['demo-002', 'demo-003']
	assert !session.player_open()

	session.show(.search)
	assert session.mode == .tag
	assert session.query == '音楽'
	assert session.visible_videos().map(it.id) == ['demo-001', 'demo-004']
}

fn test_player_lifecycle_follows_the_visible_selection() {
	mut session := new_demo_session()
	assert session.select_video('demo-003')
	assert session.open_player()
	assert session.player_open()
	assert !session.select_video('sm123')
	assert session.player_open()

	assert session.select_video('demo-002')
	assert !session.player_open()
	assert session.open_player()
	session.close_player()
	assert !session.player_open()
	assert (session.selected_video() or { panic('expected a selection') }).id == 'demo-002'

	session.search('未収録', .keyword)
	assert !session.open_player()
	assert !session.player_open()
}
