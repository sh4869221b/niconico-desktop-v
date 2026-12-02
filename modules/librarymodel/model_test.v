module librarymodel

fn test_supported_shared_tokens_are_typed_and_canonical() {
	video := parse_destination('https://nico.ms/sm987650001?fixture-private=yes#from')!
	assert video.kind == .video
	assert video.url()! == 'https://www.nicovideo.jp/watch/sm987650001'
	assert parse_destination(' sm987650001 ')! == video
	assert parse_destination('mylist/987650002')!.kind == .mylist
	assert parse_destination('user/987650002/series')!.kind == .publisher_series
	assert parse_destination('series/987650002')!.kind == .series
}

fn test_description_tokens_reject_other_origins_and_ambiguous_ids() {
	for token in ['https://evil.invalid/watch/sm987650001',
		'https://www.nicovideo.jp.evil.invalid/watch/sm987650001',
		'https://www.nicovideo.jp@evil.invalid/watch/sm987650001',
		'https://www.nicovideo.jp:443/watch/sm987650001',
		'https://www.nicovideo.jp/watch/sm987650001%2Ffoo', 'http://www.nicovideo.jp/watch/sm987650001',
		'mylist/../987650001', 'mylist/0987650001', 'mylist/１２３', 'user/me/mylist', '987650001',
		'文章 sm987650001'] {
		if _ := parse_destination(token) {
			assert false, 'ambiguous destination accepted'
		} else {
			assert err is LibraryError && err.kind == .invalid_input
		}
	}
}

fn test_windows_path_rules_allow_unicode_and_reject_nonlocal_and_ambiguous_paths() {
	assert windows_directory('C:/Users/合成 ユーザー/AppData/Local/NiconicoDesktopV/')! ==
		r'C:\Users\合成 ユーザー\AppData\Local\NiconicoDesktopV'
	assert windows_directory('d:/合成/test')! == r'd:\合成\test'
	assert windows_directory('d:/')! == 'd:\\'
	for path in ['', 'C:relative', r'\root-relative', r'\\server\share', r'\\?\C:\alias',
		r'C:\stream:other', r'C:\folder\..\alias', r'C:\trailing.', 'Z:/trailing ', 'C:/wildcard*',
		'C:/null\x00suffix'] {
		if _ := windows_directory(path) {
			assert false, 'invalid Windows path accepted'
		} else {
			assert err is LibraryError && err.kind == .invalid_input
		}
	}
}

fn test_search_validates_mode_sort_text_and_default_page() {
	key := SearchKey{ text: ' 合成 &+% ', mode: .exact_tag, sort: .likes, direction: .ascending }
	query := key.query()!
	assert query.text == '合成 &+%'
	assert query.mode == .exact_tag && query.sort == .likes && query.direction == .ascending
	assert query.offset == 0 && query.limit == 32
	for invalid in [SearchKey{ ...key, text: '' }, SearchKey{ ...key, text: '合成"引用' },
		SearchKey{ ...key, sort: .popular }, SearchKey{ ...key, sort: .recommended },
		SearchKey{ ...key, text: '合成\n入力' }] {
		if _ := invalid.query() {
			assert false, 'invalid search accepted'
		} else {
			assert err is LibraryError && err.kind == .invalid_input
		}
	}
}
