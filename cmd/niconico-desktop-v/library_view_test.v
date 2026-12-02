module main

import app

fn test_description_lists_unique_supported_destinations_in_order() {
	text := [
		'合成 （説明） [https://www.nicovideo.jp/watch/sm987650005?fixture=demo#preview]',
		'https://nico.ms/sm987650005',
		'「mylist/987650001」',
		'https://www.nicovideo.jp/user/987650002/video',
		'https://nico.ms/series/987650003',
		'https://example.invalid/watch/sm987650006',
		'https://example.invalid/?next=https://www.nicovideo.jp/watch/sm987650006',
		'https://www.nicovideo.jp@example.invalid/watch/sm987650006',
		'http://www.nicovideo.jp/watch/sm987650006',
		'https://www.nicovideo.jp/watch/sm987650006%2fother',
		'<a href="https://www.nicovideo.jp/watch/sm987650006">別の合成動画</a>',
		'https://www.nicovideo.jp/user/987650002/series',
	].join('\n')
	targets := description_destinations(text)
	assert targets.len == 4
	assert targets[0].kind == .video && targets[0].id == 'sm987650005'
	assert targets[0].url()! == 'https://www.nicovideo.jp/watch/sm987650005'
	assert targets[1].kind == .mylist && targets[1].id == '987650001'
	assert targets[2].kind == .publisher && targets[2].id == '987650002'
	assert targets[3].kind == .series && targets[3].id == '987650003'
	assert fixture_resource(targets[0]).map(it.id) == ['demo-005']
	assert fixture_resource(targets[1]).map(it.id) == ['demo-003', 'demo-005']
	assert fixture_resource(targets[2]).map(it.id) == ['demo-001', 'demo-004']
	assert fixture_resource(targets[3]).map(it.id) == ['demo-006', 'demo-005']
}

fn test_description_links_have_a_fixed_maximum() {
	text := []string{len: 24, init: 'sm9876500${index + 10}'}.join(' ')
	assert description_destinations(text).len == 16
}

fn test_fixture_sort_direction_with_a_tag_result() {
	mut session := app.new_demo_session()
	session.search('HLS', .tag)
	idx := search_sorts.index(.last_comment_at)
	assert ordered_fixture_videos(session.visible_videos(), idx, .ascending).map(it.id) == [
		'demo-006',
		'demo-005',
	]
	assert ordered_fixture_videos(session.visible_videos(), idx, .descending).map(it.id) == [
		'demo-005',
		'demo-006',
	]
}

fn test_player_acknowledgement_requires_a_complete_matching_line() {
	partial, accepted_first := accept_watch_reply('', 'diagnostic\nniconico-watch-st', 12)
	assert accepted_first == .pending
	remainder, accepted_second := accept_watch_reply(partial,
		'arted 11\nniconico-watch-started 12', 12)
	assert accepted_second == .pending
	tail, accepted_last := accept_watch_reply(remainder, '\r\nunrelated\n', 12)
	assert accepted_last == .started
	assert tail == ''
	_, mismatched := accept_watch_reply('', 'niconico-watch-started 123\n', 12)
	assert mismatched == .pending
}

fn test_player_watch_reply_settles_once_and_ignores_another_ticket() {
	tail, pending := accept_watch_reply('', 'niconico-watch-skipped 11\nniconico-watch-skip', 12)
	assert pending == .pending
	_, skipped := accept_watch_reply(tail, 'ped 12\nniconico-watch-started 12\n', 12)
	assert skipped == .skipped
	_, started :=
		accept_watch_reply('', 'niconico-watch-skipped 11\nniconico-watch-started 12\n', 12)
	assert started == .started
}
