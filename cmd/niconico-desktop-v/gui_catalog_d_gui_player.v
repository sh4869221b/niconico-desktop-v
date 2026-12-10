module main

import app
import gg
import gui
import math
import niconico
import sokol.sapp

const catalog_page_size = 32
const catalog_result_focus = u32(110)
const catalog_result_scroll = u32(111)

@[heap]
struct GuiCatalog {
	font string
mut:
	desktop           &Desktop
	input             string
	request           LookupRequest
	next_offset       ?int
	offset            int
	art               CatalogArt
	status            app.LookupStatus
	account_error     bool
	ready             bool
	logged_controls   bool
	panel             CatalogPanel
	library_cursor    int
	bookmark_input    string
	description_links []niconico.Resource
	previous_search   ?CatalogSearchView
	account_kind      AccountJobKind
	account_fixture   bool
	shell_probe       string
}

fn run_gui_catalog(font string, mut desktop Desktop) {
	desktop.initialize_watch()
	if service_player_supported() { desktop.watch_player.gui = &GuiWatchHost{} }
	mut state := &GuiCatalog{
		font:            font
		desktop:         desktop
		account_fixture: catalog_account_fixture(desktop)
	}
	mut window := gui.window(
		title:        'Niconico Desktop V'
		width:        1020
		height:       710
		state:        state
		dragndrop:    false
		cursor_blink: true
		on_init:      gui_catalog_init
		on_event:     gui_catalog_shell_key
	)
	window.set_theme(gui.theme_light_bordered)
	window.run()
	desktop.watch_player.close_stream_resources()
}

fn gui_catalog_init(mut window gui.Window) {
	mut catalog := window.state[GuiCatalog]()
	window.add_font_file(catalog.font) or {
		eprintln('日本語フォントを読み込めません: ${err.msg()}')
		sapp.quit()
		return
	}
	mut context := window.context()
	catalog.art.texture = context.new_streaming_image(catalog_art_width, catalog_art_height, 4,
		min_filter: .linear
		mag_filter: .linear
	)
	context.config = gg.Config{ ...context.config, update_fn: gui_catalog_update }
	context.ui_mode = false
	window.update_view(gui_catalog_layout)
	gui_catalog_account(mut catalog, .startup)
}

fn gui_catalog_button(id string, focus u32, text string, enabled bool,
	handler fn (&gui.Layout, mut gui.Event, mut gui.Window)) gui.View {
	return gui.button(
		id:       id
		id_focus: focus
		height:   37
		disabled: !enabled
		on_click: handler
		content:  [gui_japanese(text, 15, gui.theme().text_style.color)]
	)
}

fn gui_catalog_layout(win &gui.Window) gui.View {
	mut catalog := win.state[GuiCatalog]()
	w, h := win.window_size()
	catalog.ready = true
	mut contents := [gui_catalog_header(catalog)]
	if catalog.panel == .settings {
		contents << gui_catalog_settings(catalog)
	} else if catalog.panel != .search {
		mut window := unsafe { &gui.Window(win) }
		contents << gui_catalog_library(catalog, mut window)
	} else {
		contents << gui_catalog_search_content(catalog, w)
	}
	return gui.column(
		width:   w
		height:  h
		sizing:  gui.fixed_fixed
		padding: gui.Padding{18, 18, 18, 18}
		spacing: 10
		content: contents
	)
}

fn gui_catalog_search_content(catalog &GuiCatalog, width f32) []gui.View {
	return [
		gui_catalog_query(catalog),
		gui_catalog_filters(catalog),
		gui_japanese(gui_catalog_status(catalog) + '　' + catalog.desktop.library.message,
			15, gui.Color{70, 88, 114, 255}),
		gui.row(
			sizing:  gui.fill_fill
			spacing: 14
			padding: gui.padding_none
			content: [gui_catalog_list(catalog, width * f32(.43)), gui_catalog_detail(catalog)]
		),
	]
}

fn gui_catalog_header(catalog &GuiCatalog) gui.View {
	mut controls := [
		gui_japanese('Niconico Desktop V', 27, gui.theme().text_style.color),
		gui_catalog_panel_button(catalog, .search, 115, '検索', 'catalog-back'),
		gui_catalog_panel_button(catalog, .saved, 116, '保存検索', 'catalog-saved'),
		gui_catalog_panel_button(catalog, .bookmarks, 125, '登録一覧', 'catalog-bookmarks'),
		gui_catalog_panel_button(catalog, .settings, 117, '設定', 'catalog-settings'),
		gui.row(sizing: gui.fill_fit, padding: gui.padding_none),
		gui_japanese(gui_catalog_account_text(catalog), 14, gui.Color{70, 88, 114, 255}),
	]
	if catalog.panel != .settings && gui_catalog_has_account(catalog) {
		controls << gui_catalog_account_button(catalog, 'catalog-header-signin', 120, '公式ログイン',
			.preflight_sign_in)
	}
	return gui.row(
		sizing:  gui.fill_fit
		spacing: 9
		padding: gui.padding_none
		v_align: .middle
		content: controls
	)
}

fn gui_catalog_query(catalog &GuiCatalog) gui.View {
	return gui.row(
		sizing:  gui.fill_fit
		spacing: 8
		padding: gui.padding_none
		content: [
			gui.input(
				id:              'catalog-query'
				id_focus:        101
				sizing:          gui.fill_fixed
				height:          39
				text:            catalog.input
				placeholder:     'キーワード・タグ・動画ID・公式動画URL'
				text_style:      gui.TextStyle{ family: 'Noto Sans CJK JP', size: 16 }
				read_text:       fn (w &gui.Window) string { return w.state[GuiCatalog]().input }
				on_text_changed: fn (_ &gui.Layout, text string, mut w gui.Window) {
					mut state := w.state[GuiCatalog]()
					state.input = text
				}
				on_enter:        fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
					mut state := w.state[GuiCatalog]()
					gui_catalog_search(mut state, state.desktop.session.mode)
				}
			),
			gui_catalog_button('catalog-keyword', 102, 'キーワード検索', true,
				fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
					mut state := w.state[GuiCatalog]()
					gui_catalog_search(mut state, .keyword)
				}),
			gui_catalog_button('catalog-tag', 103, 'タグ検索', true,
				fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
					mut state := w.state[GuiCatalog]()
					gui_catalog_search(mut state, .tag)
				}),
		]
	)
}

fn gui_catalog_filters(catalog &GuiCatalog) gui.View {
	library := catalog.desktop.library
	ready := catalog.status == .ready || catalog.status == .empty
	query := catalog.request.kind == .search && catalog.request.query.text != ''
	return gui.row(
		sizing:  gui.fill_fit
		spacing: 8
		padding: gui.padding_none
		content: [
			gui_catalog_button('catalog-sort', 104, '並び順 ' + search_sort_labels[library.sort_index], true,
				fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
					mut state := w.state[GuiCatalog]()
					state.desktop.library.sort_index = (state.desktop.library.sort_index + 1) % (search_sorts.len - 1)
					gui_catalog_resort(mut state)
				}),
			gui_catalog_button('catalog-direction', 105,
				if library.direction == .ascending { '昇順' } else { '降順' }, true,
				fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
					mut state := w.state[GuiCatalog]()
					state.desktop.library.direction = if state.desktop.library.direction == .ascending {
						niconico.SortDirection.descending
					} else {
						.ascending
					}
					gui_catalog_resort(mut state)
				}),
			gui_catalog_button('catalog-save', 108,
				if catalog.desktop.session.mode == .tag {
					'タグ条件を保存'
				} else {
					'検索条件を保存'
				},
				catalog.desktop.library.store != none && catalog.input.trim_space() != '',
				fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
					mut state := w.state[GuiCatalog]()
					gui_catalog_save(mut state)
				}),
			gui.row(sizing: gui.fill_fit, padding: gui.padding_none),
			gui_catalog_button('catalog-previous', 106, '前へ', catalog.status != .loading && query && catalog.offset > 0,
				fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
					mut state := w.state[GuiCatalog]()
					gui_catalog_page(mut state, math.max(0, state.offset - catalog_page_size))
				}),
			gui_catalog_button('catalog-next', 107, '次へ', ready && query && catalog.next_offset != none,
				fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
					mut state := w.state[GuiCatalog]()
					if next := state.next_offset { gui_catalog_page(mut state, next) }
				}),
		]
	)
}

fn gui_catalog_list(catalog &GuiCatalog, width f32) gui.View {
	selected := catalog.desktop.session.selected_video() or { app.Video{} }
	mut rows := []gui.View{cap: catalog_page_size}
	for video in catalog.desktop.session.visible_videos() {
		id := video.id
		is_selected := id == selected.id
		rows << gui.row(
			id:         'catalog-row-' + id
			a11y_role:  .list_item
			a11y_label: display_line(video.title, 96)
			a11y_state: if is_selected { .selected } else { .none }
			sizing:     gui.fill_fixed
			height:     33
			padding:    gui.Padding{5, 9, 5, 9}
			v_align:    .middle
			color:      if is_selected {
				gui.Color{213, 229, 251, 255}
			} else {
				gui.theme().color_panel
			}
			content:    [gui_japanese(display_line(video.title, 52), 16, gui.theme().text_style.color)]
			on_click:   fn [id] (_ &gui.Layout, mut e gui.Event, mut w gui.Window) {
				if e.mouse_button != .left { return }
				w.set_id_focus(catalog_result_focus)
				mut state := w.state[GuiCatalog]()
				gui_catalog_select(mut state, id)
			}
		)
	}
	return gui.column(
		id:         'catalog-results'
		id_focus:   catalog_result_focus
		id_scroll:  catalog_result_scroll
		a11y_role:  .list
		a11y_label: '検索結果'
		width:      width
		sizing:     gui.fixed_fill
		spacing:    2
		padding:    gui.padding_none
		content:    rows
		on_keydown: gui_catalog_result_key
	)
}

fn gui_catalog_result_key(_ &gui.Layout, mut e gui.Event, mut w gui.Window) {
	mut state := w.state[GuiCatalog]()
	videos := state.desktop.session.visible_videos()
	if videos.len == 0 { return }
	selected := state.desktop.session.selected_video() or { return }
	mut index := 0
	for i, video in videos {
		if video.id == selected.id {
			index = i
			break
		}
	}
	key := e.key_code
	mut next := index
	if key == .up {
		next = math.max(0, index - 1)
	} else if key == .down {
		next = math.min(index + 1, videos.len - 1)
	} else if key == .home {
		next = 0
	} else if key == .end {
		next = videos.len - 1
	} else if key in [.enter, .kp_enter, .space] {
		if !e.key_repeat {
			gui_catalog_play(mut state, 'keyboard')
		}
	} else {
		return
	}
	if next != index {
		id := videos[next].id
		gui_catalog_select(mut state, id)
		w.scroll_vertical_to(catalog_result_scroll, -f32(next * 35))
	}
	e.is_handled = true
}

fn gui_catalog_select(mut catalog GuiCatalog, id string) {
	if catalog.desktop.session.select_video(id) {
		gui_catalog_update_art(mut catalog)
		catalog.desktop.watch_player.view.log('catalog-selection ${id}')
	}
}

fn gui_catalog_detail(catalog &GuiCatalog) gui.View {
	video := catalog.desktop.session.selected_video() or {
		return gui.column(
			sizing:  gui.fill_fill
			padding: gui.Padding{12, 12, 12, 12}
			content: [gui_japanese('動画を検索して選んでください', 18, gui.theme().text_style.color)]
		)
	}
	can_play := service_player_supported() && !catalog.desktop.fixture
	artwork := if catalog.art.loaded {
		gui.image(
			width:          catalog_art_width
			height:         catalog_art_height
			image_cache_id: catalog.art.texture
		)
	} else {
		gui.column(
			width:   catalog_art_width
			height:  catalog_art_height
			sizing:  gui.fixed_fixed
			h_align: .center
			v_align: .middle
			color:   gui.Color{233, 240, 250, 255}
			content: [gui_japanese(if catalog.art.inflight {
				'サムネイル取得中…'
			} else {
				'サムネイルなし'
			},
				15, gui.Color{70, 88, 114, 255})]
		)
	}
	mut contents := [
		gui_japanese(display_line(video.title, 85), 22, gui.theme().text_style.color),
		gui_japanese(if video.posted_at != '' {
			video.posted_at.all_before('T')
		} else {
			'投稿日時不明'
		},
			14, gui.Color{70, 88, 114, 255}),
		gui.button(
			id:         'catalog-thumbnail'
			id_focus:   112
			a11y_label: 'サムネイルから再生'
			padding:    gui.padding_none
			disabled:   !can_play
			content:    [artwork]
			on_click:   fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
				mut state := w.state[GuiCatalog]()
				gui_catalog_play(mut state, 'thumbnail')
			}
		),
		gui_catalog_button('catalog-play', 113, '再生', can_play,
			fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
				mut state := w.state[GuiCatalog]()
				gui_catalog_play(mut state, 'button')
			}),
	]
	if video.tags.len > 0 {
		contents << gui_japanese('タグ  ' + display_line(video.tags.join(' / '), 155), 15,
			gui.theme().text_style.color)
	}
	contents << gui.row(
		padding: gui.padding_none
		spacing: 10
		v_align: .middle
		content: [
			gui_japanese(catalog.desktop.last_viewed_text(video), 14, gui.Color{70, 88, 114, 255}),
			gui_catalog_button('catalog-links', 126, '概要欄リンク',
				description_destinations(video.description).len > 0,
				fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
					mut state := w.state[GuiCatalog]()
					if current := state.desktop.session.selected_video() {
						state.description_links = description_destinations(current.description)
						state.desktop.library.message = ''
						gui_catalog_show_library(mut state, .links, mut w)
					}
				}),
		]
	)
	if video.description != '' {
		contents << gui.text(
			text:       display_description(video.description)
			mode:       .wrap
			text_style: gui.TextStyle{ family: 'Noto Sans CJK JP', size: 15 }
		)
	}
	if catalog.desktop.player_error {
		contents << gui_japanese('プレイヤーを開けませんでした', 15, gui.Color{150, 38, 33, 255})
	}
	return gui.column(
		sizing:  gui.fill_fill
		padding: gui.Padding{10, 12, 10, 12}
		spacing: 9
		clip:    true
		content: contents
	)
}

fn gui_catalog_status(catalog &GuiCatalog) string {
	match catalog.status {
		.idle { return '検索語を入力してください' }
		.empty { return '該当する動画がありません' }
		.ready {
			count := catalog.desktop.session.visible_videos().len
			if catalog.request.kind == .resource { return resource_label(catalog.request.target) }
			mode := if catalog.request.query.mode == .exact_tag {
				'タグ検索'
			} else {
				'キーワード検索'
			}
			return '${mode}　${catalog.offset + 1}–${catalog.offset + count} / ${catalog.desktop.total}件'
		}
		else { return lookup_message(catalog.status) }
	}
}

fn gui_catalog_search(mut catalog GuiCatalog, mode app.SearchMode) {
	catalog.previous_search = none
	input := catalog.input.trim(' \t\r\n　')
	if mode == .keyword {
		if target := niconico.parse_resource(input) {
			if target.kind == .video && !catalog.desktop.fixture {
				gui_catalog_submit(mut catalog, LookupRequest{ kind: .resource, target: target })
				return
			}
		}
	}
	query := niconico.SearchQuery{
		text:      input
		mode:      if mode == .tag { .exact_tag } else { .keyword }
		sort:      search_sorts[catalog.desktop.library.sort_index]
		direction: catalog.desktop.library.direction
		limit:     catalog_page_size
	}
	catalog.desktop.session.mode = mode
	gui_catalog_submit(mut catalog, LookupRequest{ query: query })
}

fn gui_catalog_resort(mut catalog GuiCatalog) {
	if catalog.request.kind == .search && catalog.request.query.text != '' {
		query := niconico.SearchQuery{
			...catalog.request.query
			offset:    0
			sort:      search_sorts[catalog.desktop.library.sort_index]
			direction: catalog.desktop.library.direction
		}
		gui_catalog_submit(mut catalog, LookupRequest{ query: query })
	}
}

fn gui_catalog_page(mut catalog GuiCatalog, offset int) {
	query := niconico.SearchQuery{ ...catalog.request.query, offset: offset }
	gui_catalog_submit(mut catalog, LookupRequest{ query: query })
}

fn gui_catalog_submit(mut catalog GuiCatalog, req LookupRequest) {
	mut desktop := catalog.desktop
	desktop.player_error = false
	catalog.request = req
	catalog.offset = req.query.offset
	catalog.next_offset = none
	desktop.search_lookup.cancel()
	mode := if req.query.mode == .exact_tag { app.SearchMode.tag } else { .keyword }
	if desktop.fixture {
		if req.kind == .resource {
			desktop.session.set_resource_results(fixture_resource(req.target))
		} else {
			desktop.session.search(req.query.text, mode)
			ordered := ordered_fixture_videos(desktop.session.visible_videos(), desktop.library.sort_index, req.query.direction)
			desktop.session.set_search_results(req.query.text, mode, ordered)
		}
		desktop.total = desktop.session.visible_videos().len
		catalog.status = if desktop.total > 0 { .ready } else { .empty }
	} else {
		desktop.session.set_search_results(req.query.text, mode, [])
		catalog.status = .idle
		if req.kind == .resource || req.query.text != '' {
			catalog.status = .loading
			desktop.search_lookup.start(desktop.client, req)
		}
	}
	gui_catalog_update_art(mut catalog)
	desktop.watch_player.view.log('catalog-request ${catalog.status} ${catalog.offset}')
}

fn gui_catalog_update_art(mut catalog GuiCatalog) {
	selected := catalog.desktop.session.selected_video() or { app.Video{} }
	catalog.art.update_selection(selected.thumbnail_url, catalog.desktop.client)
}

fn gui_catalog_play(mut catalog GuiCatalog, source string) {
	if !service_player_supported() || catalog.desktop.fixture { return }
	video := catalog.desktop.session.selected_video() or { return }
	catalog.desktop.watch_player.view.log('catalog-play ${source} ${video.id}')
	catalog.desktop.player_error = !catalog.desktop.start_catalog_stream(video.id, video.title, none, false)
}

fn gui_catalog_account(mut catalog GuiCatalog, kind AccountJobKind) {
	mut desktop := catalog.desktop
	if !gui_catalog_has_account(catalog) || desktop.account_job != none { return }
	catalog.account_kind = kind
	if kind in [.sign_in, .settings] {
		desktop.drop_catalog_stream()
		desktop.account_cookie = ''
	}
	if catalog.account_fixture {
		gui_catalog_request_account_fixture(mut desktop, kind)
		return
	}
	$if windows && amd64 && official_signin ? {
		desktop.request_account(kind)
	}
}

fn gui_catalog_update(_ f32, ptr voidptr) {
	mut window := unsafe { &gui.Window(ptr) }
	mut catalog := window.state[GuiCatalog]()
	if !catalog.ready { return }
	mut desktop := catalog.desktop
	mut refresh := desktop.poll_catalog_stream()
	had_account_job := desktop.account_job != none
	if result := desktop.take_account_result() {
		if desktop.account_cookie != result.cookie { desktop.drop_catalog_stream() }
		desktop.account_cookie = result.cookie
		catalog.account_error = result.window_failed
		if catalog.account_fixture {
			desktop.watch_player.view.log('catalog-account-result ${result.kind} ${result.status}')
		}
		if result.kind == .preflight_sign_in && result.status != .signed_in {
			gui_catalog_account(mut catalog, .sign_in)
		}
		refresh = true
	} else if had_account_job && desktop.account_job == none {
		refresh = true
	}
	if !desktop.fixture {
		if result := desktop.search_lookup.poll(desktop.client) {
			catalog.status = result.status
			if result.status in [.ready, .empty] {
				desktop.total = result.total
				catalog.next_offset = result.next_offset
				if result.request.kind == .resource {
					desktop.session.set_resource_results(result.videos)
				} else {
					mode := if result.request.query.mode == .exact_tag {
						app.SearchMode.tag
					} else {
						.keyword
					}
					desktop.session.set_search_results(result.request.query.text, mode, result.videos)
				}
				gui_catalog_update_art(mut catalog)
				window.scroll_vertical_to(catalog_result_scroll, 0)
				desktop.watch_player.view.log('service-results ${desktop.session.visible_videos().len}')
			}
			desktop.watch_player.view.log('catalog-response ${result.status} ${catalog.offset} ${desktop.session.visible_videos().len}')
			refresh = true
		} else if desktop.search_lookup.state.status != catalog.status {
			catalog.status = desktop.search_lookup.state.status
			desktop.watch_player.view.log('catalog-response ${catalog.status} ${catalog.offset} 0')
			refresh = true
		}
	}
	if catalog.art.poll(desktop.client, mut window) {
		desktop.watch_player.view.log('catalog-thumbnail ${int(catalog.art.loaded)}')
		refresh = true
	}
	gui_catalog_shell_probe(mut catalog, window)
	gui_catalog_probe(mut catalog, window)
	if refresh { window.update_window() }
	mut context := window.context()
	context.ui_mode = !(desktop.watch_player.active() || desktop.account_job != none
		|| desktop.search_lookup.state.status == .loading || catalog.art.inflight)
}

fn gui_catalog_probe(mut catalog GuiCatalog, win &gui.Window) {
	$if watch_ui_probe ? {
		mut player := catalog.desktop.watch_player
		if player.view.trace == none { return }
		mut coords := []int{}
		for id in ['catalog-query', 'catalog-keyword', 'catalog-results', 'catalog-tag', 'catalog-sort',
			'catalog-direction', 'catalog-previous', 'catalog-next'] {
			layout := win.find_layout_by_id(id) or { return }
			shape := layout.shape
			coords << int(if id == 'catalog-results' {
				shape.x + 80
			} else {
				shape.x + shape.width / 2
			})
			coords << int(if id == 'catalog-results' {
				shape.y + 17
			} else {
				shape.y + shape.height / 2
			})
		}
		if !catalog.logged_controls {
			catalog.logged_controls = true
			player.view.log('catalog-controls ${coords.map(it.str()).join(' ')}')
		}
		video := catalog.desktop.session.selected_video() or { return }
		if thumbnail := win.find_layout_by_id('catalog-thumbnail') {
			s := thumbnail.shape
			play := win.find_layout_by_id('catalog-play') or { return }
			state := '${video.id} ${int(s.x + s.width / 2)} ${int(s.y + s.height / 2)} ${int(play.shape.x + play.shape.width / 2)} ${int(play.shape.y + play.shape.height / 2)} ${video.posted_at.all_before('T')} ${video.tags.len}'
			if state != player.last_list_probe {
				player.last_list_probe = state
				player.view.log('catalog-detail ${state}')
			}
		}
	}
}
