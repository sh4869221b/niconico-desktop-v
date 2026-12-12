module main

import app
import librarymodel
import niconico
import os
import rand
import ui

const search_sorts = [
	niconico.SearchSort.posted_at,
	.views,
	.last_comment_at,
	.likes,
	.comments,
	.mylists,
	.duration,
	.popular,
]
const search_sort_labels = ['投稿日時', '再生数', '最新コメント', 'いいね数',
	'コメント数', 'マイリスト数', '再生時間', '人気']
const fixture_library_ids = {
	'demo-001': 'sm987650001'
	'demo-002': 'sm987650002'
	'demo-003': 'sm987650003'
	'demo-004': 'sm987650004'
	'demo-005': 'sm987650005'
	'demo-006': 'sm987650006'
}

enum LibraryPanel {
	results
	searches
	bookmarks
	links
}

struct DesktopLibrary {
mut:
	store      ?librarymodel.Store
	snapshot   librarymodel.Snapshot
	panel      LibraryPanel
	links      []niconico.Resource
	sort_index int
	direction  niconico.SortDirection
	message    string
}

fn load_desktop_library(fixture bool, portable bool) DesktopLibrary {
	store := librarymodel.open_store(library_directory(fixture, portable) or {
		return DesktopLibrary{
			message: '保存先を開けませんでした'
		}
	}) or { return DesktopLibrary{
		message: '保存先を開けませんでした'
	} }
	snapshot := store.load() or {
		return DesktopLibrary{
			message: '保存データを読み込めませんでした'
		}
	}
	return DesktopLibrary{
		store:    store
		snapshot: snapshot
	}
}

fn library_directory(fixture bool, portable bool) !string {
	if visitor_build() { return error('visitor has no persistent library') }
	$if login_qa ? {
		// Both the catalog and the playback process use the checked QA root.
		return librarymodel.default_directory()
	}
	if !fixture {
		$if windows {
			if portable {
				local := os.getenv('LOCALAPPDATA')
				if !os.is_abs_path(local) {
					return error('isolated library needs LocalAppData')
				}
				return os.join_path(local, 'NiconicoDesktopV-Portable')
			}
		}
		return librarymodel.default_directory()
	}
	if directory := os.getenv_opt('NICONICO_FIXTURE_LIBRARY_DIR') {
		if !os.is_abs_path(directory) {
			return error('fixture library directory must be absolute')
		}
		// Scope even explicitly supplied fixture roots to a dedicated subdirectory.
		return os.join_path(directory, 'niconico-desktop-v-fixture')
	}
	return os.join_path(os.temp_dir(), 'niconico-desktop-v-fixture-' + rand.uuid_v4())
}

fn (desktop &Desktop) search_key(window &ui.Window, mode app.SearchMode) librarymodel.SearchKey {
	return librarymodel.SearchKey{
		text:      window.get_or_panic[ui.TextBox]('query').get_text().trim(' \t\r\n　')
		mode:      if mode == .tag { .exact_tag } else { .keyword }
		sort:      search_sorts[desktop.library.sort_index]
		direction: desktop.library.direction
	}
}

fn (mut desktop Desktop) next_sort(button &ui.Button) {
	sort_count := if desktop.fixture { search_sorts.len } else { search_sorts.len - 1 }
	desktop.library.sort_index = (desktop.library.sort_index + 1) % sort_count
	if search_sorts[desktop.library.sort_index] == .popular {
		desktop.library.direction = .descending
	}
	desktop.refresh_library_controls(button.ui.window)
}

fn (mut desktop Desktop) flip_direction(button &ui.Button) {
	desktop.library.direction = if desktop.library.direction == .descending {
		.ascending
	} else {
		.descending
	}
	desktop.refresh_library_controls(button.ui.window)
}

fn (desktop &Desktop) refresh_library_controls(window &ui.Window) {
	mut sort := window.get_or_panic[ui.Button]('sort')
	mut direction := window.get_or_panic[ui.Button]('direction')
	mut status := window.get_or_panic[ui.Label]('library-status')
	mut save := window.get_or_panic[ui.Button]('save-search')
	mut register := window.get_or_panic[ui.Button]('register')
	sort.set_text('並び順 ' + search_sort_labels[desktop.library.sort_index])
	direction.set_text(if desktop.library.direction == .ascending { '昇順' } else { '降順' })
	direction.disabled = search_sorts[desktop.library.sort_index] == .popular
	available := desktop.library.store != none
	save.set_text(if desktop.session.mode == .tag {
		'タグ条件を保存'
	} else {
		'検索条件を保存'
	})
	save.disabled = !available
	register.disabled = !available
	status.set_text(desktop.library.message)
	mut state := window.get_ui()
	state.refresh()
}

fn (mut desktop Desktop) save_search(button &ui.Button) {
	window := button.ui.window
	key := desktop.search_key(window, desktop.session.mode)
	if desktop.library.remember_search(key) && desktop.library.panel == .searches {
		desktop.refresh_results(window)
	}
	desktop.refresh_library_controls(window)
}

fn (mut library DesktopLibrary) remember_search(key librarymodel.SearchKey) bool {
	store := library.store or { return false }
	if _ := key.query() {
		if snapshot := store.save_search(librarymodel.SavedSearch{ key: key }) {
			library.snapshot = snapshot
			library.message = '検索条件を保存しました'
			return true
		} else {
			library.message = '検索条件を保存できませんでした'
		}
	} else {
		library.message = '検索語と並び順を確認してください'
	}
	return false
}

fn saved_search_label(key librarymodel.SearchKey, length int) string {
	mode := if key.mode == .exact_tag { 'タグ' } else { '語句' }
	order := if key.direction == .ascending { '↑' } else { '↓' }
	index := search_sorts.index(key.sort)
	sort := if index >= 0 { search_sort_labels[index] } else { '' }
	return '${mode} ${display_line(key.text, length)} ・ ${sort}${order}'
}

fn (mut desktop Desktop) register_resource(button &ui.Button) {
	window := button.ui.window
	mut input := window.get_or_panic[ui.TextBox]('bookmark-url')
	if desktop.library.remember_bookmark(input.get_text()) {
		input.set_text('')
		desktop.library.panel = .bookmarks
		desktop.refresh_results(window)
	}
	desktop.refresh_library_controls(window)
}

fn (mut library DesktopLibrary) remember_bookmark(input string) bool {
	store := library.store or { return false }
	target := librarymodel.parse_destination(input) or {
		library.message = '公式の登録先を確認してください'
		return false
	}
	if target.kind !in [.mylist, .publisher, .series] {
		library.message = '登録できるのはマイリスト・投稿者・シリーズです'
		return false
	}
	library.snapshot = store.save_bookmark(librarymodel.Bookmark{ target: target }) or {
		library.message = '登録できませんでした'
		return false
	}
	library.message = '登録しました'
	return true
}

fn bookmark_label(entry librarymodel.Bookmark) string {
	name := if entry.name == '' { resource_label(entry.target) } else { entry.name }
	return display_line(name, 48)
}

fn (mut desktop Desktop) show_saved_searches(button &ui.Button) {
	desktop.library.panel = .searches
	desktop.refresh_results(button.ui.window)
}

fn (mut desktop Desktop) show_bookmarks(button &ui.Button) {
	desktop.library.panel = .bookmarks
	desktop.refresh_results(button.ui.window)
}

fn (mut desktop Desktop) show_description_links(button &ui.Button) {
	desktop.update_description_links()
	desktop.library.panel = .links
	desktop.refresh_results(button.ui.window)
}

fn (mut desktop Desktop) update_description_links() {
	if video := desktop.session.selected_video() {
		desktop.library.links = description_destinations(video.description)
	} else {
		desktop.library.links.clear()
	}
}

fn (desktop &Desktop) add_library_rows(mut list ui.ListBox) {
	match desktop.library.panel {
		.results {}
		.searches {
			for i, entry in desktop.library.snapshot.searches {
				list.add_item(i.str(), saved_search_label(entry.key, 11))
			}
		}
		.bookmarks {
			for i, entry in desktop.library.snapshot.bookmarks {
				list.add_item(i.str(), bookmark_label(entry))
			}
		}
		.links {
			for i, target in desktop.library.links {
				list.add_item(i.str(), resource_label(target))
			}
		}
	}
}

fn (mut desktop Desktop) open_library_row(list &ui.ListBox) {
	index := list.selected_item_at()
	if index < 0 { return }
	window := list.ui.window
	match desktop.library.panel {
		.results {}
		.searches {
			if index >= desktop.library.snapshot.searches.len { return }
			key := desktop.library.snapshot.searches[index].key
			sort_index := search_sorts.index(key.sort)
			if sort_index < 0 { return }
			desktop.library.sort_index = sort_index
			desktop.library.direction = key.direction
			mut query := window.get_or_panic[ui.TextBox]('query')
			query.set_text(key.text)
			desktop.run_search(window, if key.mode == .exact_tag { .tag } else { .keyword })
		}
		.bookmarks {
			if index >= desktop.library.snapshot.bookmarks.len { return }
			desktop.open_resource(window, desktop.library.snapshot.bookmarks[index].target)
		}
		.links {
			if index >= desktop.library.links.len { return }
			desktop.open_resource(window, desktop.library.links[index])
		}
	}
}

fn resource_label(target niconico.Resource) string {
	kind := match target.kind {
		.video { '動画' }
		.publisher { '投稿者' }
		.mylist { 'マイリスト' }
		.series { 'シリーズ' }
		.publisher_mylists { '投稿者のマイリスト' }
		.publisher_series { '投稿者のシリーズ' }
	}

	return '${kind} ${target.id}'
}

fn description_destinations(description string) []niconico.Resource {
	mut targets := []niconico.Resource{}
	// Parse complete tokens without scanning for URLs inside them.
	for token in description.fields() {
		value := token.trim('()[]「」『』【】。、')
		if !value.starts_with('https://') && !value.starts_with('mylist/')
			&& !value.starts_with('user/') && !value.starts_with('series/')
			&& !value.starts_with('sm') && !value.starts_with('nm') && !value.starts_with('so') {
			continue
		}
		target := librarymodel.parse_destination(value) or { continue }
		if target.kind in [.video, .mylist, .publisher, .series] && target !in targets {
			targets << target
			if targets.len == 16 { break
			 }
		}
	}
	return targets
}

fn (mut desktop Desktop) open_resource(window &ui.Window, target niconico.Resource) {
	if target.kind !in [.video, .mylist, .publisher, .series] {
		desktop.library.message = 'この登録先の表示は未対応です'
		desktop.refresh_library_controls(window)
		return
	}
	if desktop.session.collection == .search {
		desktop.search_total = desktop.total
		status := desktop.search_lookup.state.status
		desktop.search_status = if status == .loading { .idle } else { status }
	}
	desktop.search_lookup.cancel()
	desktop.total = -1
	desktop.player_error = false
	desktop.library.panel = .results
	desktop.resource_heading = resource_label(target)
	if desktop.fixture {
		desktop.session.set_resource_results(fixture_resource(target))
	} else {
		desktop.session.set_resource_results([])
		if target.kind == .video {
			desktop.search_lookup.start(desktop.client, LookupRequest{
				kind:   .resource
				target: target
			})
		} else {
			desktop.search_lookup.state.status = .unsupported
		}
	}
	desktop.refresh_results(window)
	desktop.update_redraw(window)
}

fn fixture_resource(target niconico.Resource) []app.Video {
	session := app.new_demo_session()
	ids := match target.kind {
		.video {
			fixture_library_ids.keys().filter(fixture_library_ids[it] == target.id)
		}
		.mylist {
			if target.id == '987650001' { ['demo-003', 'demo-005'] } else { []string{} }
		}
		.publisher {
			if target.id == '987650002' { ['demo-001', 'demo-004'] } else { []string{} }
		}
		.series {
			if target.id == '987650003' { ['demo-006', 'demo-005'] } else { []string{} }
		}
		else {
			[]string{}
		}
	}

	mut videos := []app.Video{}
	for id in ids {
		for video in session.visible_videos() {
			if video.id == id { videos << video }
		}
	}
	return videos
}

fn (desktop &Desktop) last_viewed_text(video app.Video) string {
	if visitor_build() { return 'ゲスト検証中・履歴は保存しません' }
	id := if desktop.fixture { fixture_library_ids[video.id] } else { video.id }
	if visit := desktop.library.snapshot.last_viewed(id) {
		return '前回視聴 ' + visit.watched_at().local().format()
	}
	return if desktop.library.store != none {
		'視聴履歴なし'
	} else {
		'視聴履歴を利用できません'
	}
}

// Each synthetic sort has a fixed ascending order for its six mock values.
const fixture_sort_orders = [
	'654321',
	'251346',
	'214635',
	'146523',
	'631452',
	'325614',
	'162435',
	'241365',
]

fn ordered_fixture_videos(videos []app.Video, sort_index int, direction niconico.SortDirection) []app.Video {
	order := fixture_sort_orders[sort_index]
	mut sorted := []app.Video{cap: videos.len}
	for step in 0 .. order.len {
		index := if direction == .ascending { step } else { order.len - step - 1 }
		id := 'demo-00' + order[index..index + 1]
		for video in videos {
			if video.id == id {
				sorted << video
				break
			}
		}
	}
	return sorted
}
