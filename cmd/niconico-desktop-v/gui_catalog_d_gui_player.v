module main

import app
import gg
import gui
import math
import niconico
import sokol.sapp
import time

const catalog_page_size = 32
const catalog_result_focus = u32(299)
const catalog_result_scroll = u32(111)
const catalog_card_height = f32(149)
const catalog_detail_scroll = u32(119)
const catalog_publisher_focus = u32(128)
const catalog_card_focus_base = u32(300)

struct CatalogTilePress {
	id     string
	x      f32
	y      f32
	scroll f32
}

@[heap]
struct GuiCatalog {
	font string
mut:
	desktop           &Desktop
	input             string
	ime_active        bool
	request           LookupRequest
	next_offset       ?int
	offset            int
	art               CatalogArt
	tiles             CatalogTiles
	restore_scroll    ?f32
	search_scroll     f32
	tile_press        ?CatalogTilePress
	last_tile         ?CatalogTilePress
	last_tile_at      u64
	view_probe        string
	card_probe        string
	status            app.LookupStatus
	account_error     bool
	ready             bool
	logged_controls   bool
	panel             CatalogPanel
	library_cursor    int
	bookmark_input    string
	description_links []niconico.Resource
	history           []CatalogSearchView
	account_kind      AccountJobKind
	account_fixture   bool
	shell_probe       string
}

fn run_gui_catalog(font string, mut desktop Desktop) {
	desktop.initialize_watch()
	if service_player_supported() { desktop.watch_player.gui = &GuiWatchHost{fixture: desktop.service_probe} }
	mut state := &GuiCatalog{
		font:            font
		desktop:         desktop
		account_fixture: catalog_account_fixture(desktop)
	}
	mut window := gui.window(
		title:        $if login_qa ? {
			'Niconico Desktop V - Login QA'
		} $else {
			if visitor_build() { 'Niconico Desktop V - Visitor' } else { 'Niconico Desktop V' }
		}
		width:        1020
		height:       710
		state:        state
		dragndrop:    false
		cursor_blink: true
		on_init:      gui_catalog_init
		on_event:     gui_catalog_shell_key
	)
	window.set_theme(gui_desktop_theme())
	window.run()
	desktop.watch_player.close_stream_resources()
	$if login_qa ? {
		// A visible catalog can close while its hidden startup WebView2 still
		// owns the UDF. Keep the catalog lock until the existing worker finishes
		// its controller/browser shutdown. Never apply its result after close.
		if state.account_kind == .startup {
			if job := desktop.account_job {
				select {
					_ := <-job {}
					// Cap shutdown at the existing WebView2 browser-exit budget.
					12 * time.second { exit(16) }
				}
			}
		}
	}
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
	for _ in 0 .. catalog_page_size {
		catalog.tiles.textures << context.new_streaming_image(catalog_tile_width,
			catalog_tile_height, 4,
			min_filter: .linear
			mag_filter: .linear
		)
	}
	context.config = gg.Config{ ...context.config, update_fn: gui_catalog_update }
	context.ui_mode = false
	window.update_view(gui_catalog_layout)
	$if windows && amd64 {
		gui_catalog_attach_ime(mut window)
	}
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
	mut contents := []gui.View{}
	if catalog.panel == .search { contents << gui_catalog_query(catalog, win) }
	contents << gui_catalog_header(catalog)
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

fn gui_catalog_is_detail(catalog &GuiCatalog) bool {
	return catalog.request.kind == .resource && catalog.request.target.kind != .publisher
}

fn gui_catalog_search_content(catalog &GuiCatalog, width f32) []gui.View {
	mut content := [
		gui_catalog_filters(catalog),
		gui_japanese(gui_catalog_status(catalog) + '　' + catalog.desktop.library.message,
			15, gui.Color{70, 88, 114, 255}),
	]
	if gui_catalog_is_detail(catalog) {
		content << gui.column(
			id: 'catalog-detail-scroll'
			id_scroll: catalog_detail_scroll
			sizing:  gui.fill_fill
			padding: gui.padding_none
			clip:    true
			content: [gui_catalog_detail(catalog)]
		)
	} else {
		content << gui_catalog_list(catalog, width - 36)
	}
	return content
}

fn gui_catalog_header(catalog &GuiCatalog) gui.View {
	mut controls := [
		gui_japanese('Niconico Desktop V', 27, gui.theme().text_style.color),
		gui_catalog_panel_button(catalog, .saved, 116, '保存検索', 'catalog-saved'),
		gui_catalog_panel_button(catalog, .bookmarks, 125, '登録一覧', 'catalog-bookmarks'),
		gui_catalog_panel_button(catalog, .settings, 117, '設定', 'catalog-settings'),
		gui.row(sizing: gui.fill_fit, padding: gui.padding_none),
		gui_japanese(gui_catalog_account_text(catalog), 14, gui.Color{70, 88, 114, 255}),
	]
	if catalog.panel != .search {
		controls << gui_catalog_panel_button(catalog, .search, 115, '検索へ', 'catalog-back')
	}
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

fn gui_catalog_query(catalog &GuiCatalog, win &gui.Window) gui.View {
	mut display := catalog.input
	$if windows && amd64 {
		if win.is_focus(101) { display = win.inline_ime_display(catalog.input) }
	}
	return gui.row(
		sizing:  gui.fill_fit
		spacing: 8
		padding: gui.padding_none
		content: [
			gui_catalog_panel_button(catalog, .search, 115, '戻る', 'catalog-back'),
			gui.input(
				id:              'catalog-query'
				id_focus:        101
				sizing:          gui.fill_fixed
				height:          39
				text:            display
				placeholder:     'キーワード・タグ・動画ID・公式動画URL'
				text_style:      gui.TextStyle{ family: 'Noto Sans CJK JP', size: 16 }
				read_text:       fn (w &gui.Window) string { return w.state[GuiCatalog]().input }
				on_key_down:     fn (_ &gui.Layout, mut e gui.Event, mut w gui.Window) {
					$if watch_ui_probe ? {
						mut state := w.state[GuiCatalog]()
						if visitor_build() && state.desktop.service_probe && e.modifiers == .ctrl {
							mut view := state.desktop.watch_player.view
							view.log('catalog-test-shortcut ${int(e.key_code == .invalid)} ${int(e.key_code in [.a, .c, .v])}')
						}
					}
				}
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
	publisher := catalog.request.kind == .resource && catalog.request.target.kind == .publisher
	query := publisher || (catalog.request.kind == .search && catalog.request.query.text != '')
	return gui.row(
		sizing:  gui.fill_fit
		spacing: 8
		padding: gui.padding_none
		content: [
			gui_catalog_button('catalog-sort', 104, '並び順 ' + search_sort_labels[library.sort_index], !publisher,
				fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
					mut state := w.state[GuiCatalog]()
					state.desktop.library.sort_index = (state.desktop.library.sort_index + 1) % (search_sorts.len - 1)
					gui_catalog_resort(mut state)
				}),
			gui_catalog_button('catalog-direction', 105,
				if library.direction == .ascending { '昇順' } else { '降順' }, !publisher,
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
				!publisher && catalog.desktop.library.store != none && catalog.input.trim_space() != '',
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
	for i, video in catalog.desktop.session.visible_videos() {
		rows << gui_catalog_card(catalog, video, i, selected.id == video.id, width)
	}
	return gui.column(
		id:         'catalog-results'
		id_focus:   catalog_result_focus
		id_scroll:  catalog_result_scroll
		a11y_role:  .list
		a11y_label: '検索結果'
		width:      width
		sizing:     gui.fixed_fill
		spacing:    5
		padding:    gui.padding_none
		content:    rows
		on_keydown: gui_catalog_result_key
	)
}

fn gui_catalog_can_retry(catalog &GuiCatalog, id string) bool {
	host := catalog.desktop.watch_player.gui
	return host != unsafe { nil } && host.retry_video == id
}

fn gui_catalog_card(catalog &GuiCatalog, video app.Video, index int, selected bool, width f32) gui.View {
	id := video.id
	// Leave room for full-width Japanese glyphs beside the artwork.
	chars := int(math.max(f32(12), (width - catalog_tile_width - 44) / 17))
	tone := gui.Color{70, 88, 114, 255}
	last_viewed := catalog.desktop.last_viewed_text(video)
	retry := gui_catalog_can_retry(catalog, id)
	note := if last_viewed.starts_with('前回視聴 ') {
		last_viewed
	} else {
		display_line(video.description, 68)
	}
	artwork := if texture := catalog.tiles.texture(video.thumbnail_url) {
		gui.image(width: catalog_tile_width, height: catalog_tile_height, image_cache_id: texture)
	} else {
		gui_japanese('▶', 20, tone)
	}
	return gui.row(
		id:         'catalog-row-' + id
		a11y_role:  .list_item
		a11y_state: if selected { .selected } else { .none }
		sizing:     gui.fill_fixed
		height:     catalog_card_height
		padding:    gui.Padding{8, 10, 8, 10}
		spacing:    12
		v_align:    .middle
		color:      if selected { gui.Color{220, 234, 249, 255} } else { gui.theme().color_panel }
		content:    [
			gui.column(
				id:           'catalog-tile-' + id
				id_focus:     catalog_card_focus_base + u32(index * 2)
				color_border: gui.Color{133, 161, 199, 255}
				size_border:  1
				amend_layout: fn (mut layout gui.Layout, mut w gui.Window) {
					if w.is_focus(layout.shape.id_focus) {
						layout.shape.color_border = gui.Color{43, 93, 161, 255}
						layout.shape.size_border = 2
					}
				}
				a11y_role:    .button
				a11y_label:   display_line(video.title, 96) + if retry { 'をもう一度再生' } else { 'を再生' }
				sizing:       gui.fixed_fixed
				width:        catalog_tile_width
				height:       catalog_tile_height
				h_align:      .center
				v_align:      .middle
				padding:      gui.padding_none
				color:        gui.Color{233, 240, 250, 255}
				content:      [artwork]
				on_click:     fn [id] (layout &gui.Layout, mut e gui.Event, mut w gui.Window) {
					if e.mouse_button != .left { return }
					mut state := w.state[GuiCatalog]()
					w.set_id_focus(catalog_result_focus)
					state.tile_press = CatalogTilePress{
						id:     id
						x:      layout.shape.x + e.mouse_x
						y:      layout.shape.y + e.mouse_y
						scroll: w.scroll_vertical_pct(catalog_result_scroll)
					}
					e.is_handled = true
				}
			),
			gui.column(
				sizing:  gui.fill_fit
				padding: gui.padding_none
				spacing: 3
				content: [
					gui.button(
						id:         'catalog-title-' + id
						id_focus:   catalog_card_focus_base + u32(index * 2 + 1)
						a11y_label: display_line(video.title, 96) + 'の詳細'
						sizing:     gui.fill_fit
						padding:    gui.Padding{3, 6, 3, 6}
						h_align:    .left
						content:    [gui_japanese(display_line(video.title, chars), 16,
							gui.theme().text_style.color)]
						on_click:   fn [id] (_ &gui.Layout, mut e gui.Event, mut w gui.Window) {
							if e.mouse_button != .left { return }
							mut state := w.state[GuiCatalog]()
							gui_catalog_open_title(mut state, id, mut w)
						}
					),
					gui_catalog_metadata(video, 'card-' + id, chars),
					gui_japanese(display_line(video.tags.join(' / '), chars), 13, tone),
					gui_japanese(display_line(if retry { 'サムネイルで再試行　' + note } else { note }, chars), 13, tone),
				]
			),
		]
		on_click:   fn [id] (_ &gui.Layout, mut e gui.Event, mut w gui.Window) {
			if e.mouse_button != .left { return }
			mut state := w.state[GuiCatalog]()
			w.set_id_focus(catalog_result_focus)
			gui_catalog_select(mut state, id)
		}
	)
}

fn gui_catalog_open_title(mut catalog GuiCatalog, id string, mut w gui.Window) {
	gui_catalog_select(mut catalog, id)
	catalog.search_scroll = w.scroll_vertical_pct(catalog_result_scroll)
	target_id := if catalog.desktop.fixture { fixture_library_ids[id] or { return } } else { id }
	target := niconico.Resource{ kind: .video, id: target_id }
	gui_catalog_open_destination(mut catalog, target)
	// Space may also deliver a character event after opening the detail.
	w.set_id_focus(catalog_result_focus)
}

fn gui_catalog_tile_input(mut catalog GuiCatalog, e &gui.Event, mut w gui.Window) {
	press := catalog.tile_press or { return }
	displacement := fn [press] (x f32, y f32) f32 {
		dx, dy := press.x - x, press.y - y
		return dx * dx + dy * dy
	}
	if e.typ in [.mouse_scroll, .unfocused] || (e.typ == .mouse_move && displacement(e.mouse_x, e.mouse_y) > 36) {
		catalog.tile_press = none
		return
	}
	if e.typ != .mouse_up || e.mouse_button != .left { return }
	catalog.tile_press = none
	layout := w.find_layout_by_id('catalog-tile-' + press.id) or { return }
	if displacement(e.mouse_x, e.mouse_y) > 36 || w.scroll_vertical_pct(catalog_result_scroll) != press.scroll || !layout.shape.point_in_shape(e.mouse_x, e.mouse_y) {
		return
	}
	now := time.sys_mono_now()
	if last := catalog.last_tile {
		if last.id == press.id && now - catalog.last_tile_at <= u64(500 * time.millisecond)
			&& displacement(last.x, last.y) <= 25 {
			return
		}
	}
	catalog.last_tile = press
	catalog.last_tile_at = now
	for video in catalog.desktop.session.visible_videos() {
		if video.id == press.id {
			gui_catalog_play_video(mut catalog, video, 'thumbnail')
			break
		}
	}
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
	} else if key in [.enter, .kp_enter] {
		if !e.key_repeat { gui_catalog_open_title(mut state, selected.id, mut w) }
	} else if key == .space {
		if !e.key_repeat { gui_catalog_play(mut state, 'keyboard') }
	} else {
		return
	}
	if next != index {
		id := videos[next].id
		gui_catalog_select(mut state, id)
		gui_catalog_reveal_result(id, mut w)
	}
	e.is_handled = true
}

fn gui_catalog_reveal_result(id string, mut w gui.Window) {
	viewport := w.find_layout_by_id('catalog-results') or { return }
	row := w.find_layout_by_id('catalog-row-' + id) or { return }
	top := viewport.shape.y
	bottom := top + viewport.shape.height
	if row.shape.y < top {
		w.scroll_vertical_by(catalog_result_scroll, top - row.shape.y)
	} else if row.shape.y + row.shape.height > bottom {
		w.scroll_vertical_by(catalog_result_scroll, bottom - row.shape.y - row.shape.height)
	}
}

fn gui_catalog_card_key(mut catalog GuiCatalog, e &gui.Event, mut w gui.Window) {
	if catalog.panel != .search || gui_catalog_is_detail(catalog) { return }
	focus := w.id_focus()
	if focus < catalog_card_focus_base { return }
	card_focus := int(focus - catalog_card_focus_base)
	videos := catalog.desktop.session.visible_videos()
	index := card_focus / 2
	if index >= videos.len { return }
	video := videos[index]
	if e.key_code == .tab {
		gui_catalog_select(mut catalog, video.id)
		gui_catalog_reveal_result(video.id, mut w)
	} else if e.key_code in [.enter, .kp_enter, .space] && !e.key_repeat {
		if card_focus % 2 == 0 {
			gui_catalog_play_video(mut catalog, video, 'thumbnail-keyboard')
		} else {
			gui_catalog_open_title(mut catalog, video.id, mut w)
		}
	}
}

fn gui_catalog_select(mut catalog GuiCatalog, id string) {
	if catalog.desktop.session.select_video(id) {
		gui_catalog_update_art(mut catalog)
		catalog.desktop.watch_player.view.log('catalog-selection ${id}')
	}
}

fn gui_catalog_open_publisher(mut w gui.Window) {
	mut catalog := w.state[GuiCatalog]()
	if catalog.panel != .search || !gui_catalog_is_detail(catalog) { return }
	video := catalog.desktop.session.selected_video() or { return }
	target := video.publisher_videos or { return }
	catalog.search_scroll = w.scroll_vertical_pct(catalog_detail_scroll)
	gui_catalog_open_destination(mut catalog, target)
	w.set_id_focus(catalog_result_focus)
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
		gui_catalog_metadata(video, 'detail', 70),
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
		gui_catalog_button('catalog-play', 113, if gui_catalog_can_retry(catalog, video.id) {
			'もう一度再生'
		} else {
			'再生'
		}, can_play,
			fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
				mut state := w.state[GuiCatalog]()
				gui_catalog_play(mut state, 'button')
			}),
	]
	if video.publisher_videos != none {
		contents << gui_catalog_button('catalog-publisher', catalog_publisher_focus, '投稿者の投稿動画', true,
			fn (_ &gui.Layout, mut e gui.Event, mut w gui.Window) {
				e.is_handled = true
				gui_catalog_open_publisher(mut w)
			})
	}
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
	catalog.history.clear()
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
	gui_catalog_submit(mut catalog, LookupRequest{ ...catalog.request, query: query })
}

fn gui_catalog_submit(mut catalog GuiCatalog, req LookupRequest) {
	mut desktop := catalog.desktop
	desktop.player_error = false
	catalog.restore_scroll = none
	catalog.tile_press = none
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
		if !gui_catalog_is_detail(catalog) { catalog.tiles.set_page(desktop.session.visible_videos()) }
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
	url := if catalog.request.kind == .resource { selected.thumbnail_url } else { '' }
	catalog.art.update_selection(url, catalog.desktop.client)
}

fn gui_catalog_play(mut catalog GuiCatalog, source string) {
	video := catalog.desktop.session.selected_video() or { return }
	gui_catalog_play_video(mut catalog, video, source)
}

fn gui_catalog_play_video(mut catalog GuiCatalog, video app.Video, source string) {
	if !service_player_supported() || catalog.desktop.fixture { return }
	catalog.desktop.watch_player.view.log('catalog-play ${source} ${video.id}')
	catalog.desktop.player_error = !catalog.desktop.start_catalog_stream(video.id, video.title, none, false)
	catalog.desktop.watch_player.history_pending = !catalog.desktop.player_error && !visitor_build()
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
	$if windows && amd64 {
		gui_catalog_position_ime(mut window)
	}
	mut desktop := catalog.desktop
	mut refresh := desktop.poll_catalog_stream()
	had_account_job := desktop.account_job != none
	if result := desktop.take_account_result() {
		if desktop.account_cookie != result.cookie { desktop.drop_catalog_stream() }
		desktop.account_cookie = result.cookie
		catalog.account_error = result.window_failed
		$if login_qa_ci ? {
			desktop.watch_player.view.log('qa-account ${result.kind} ${result.status} ${int(result.window_failed)}')
		}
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
				if !gui_catalog_is_detail(catalog) { catalog.tiles.set_page(result.videos) }
				gui_catalog_update_art(mut catalog)
				window.scroll_vertical_to(if gui_catalog_is_detail(catalog) { catalog_detail_scroll } else { catalog_result_scroll }, 0)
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
	if scroll := catalog.restore_scroll {
		detail := gui_catalog_is_detail(catalog)
		if _ := window.find_layout_by_id(if detail { 'catalog-detail-scroll' } else { 'catalog-results' }) {
			window.scroll_vertical_to_pct(if detail { catalog_detail_scroll } else { catalog_result_scroll }, scroll)
			catalog.restore_scroll = none
			refresh = true
		}
	}
	if catalog.panel == .search && catalog.restore_scroll == none {
		catalog.search_scroll = window.scroll_vertical_pct(if gui_catalog_is_detail(catalog) { catalog_detail_scroll } else { catalog_result_scroll })
	}
	if catalog.tiles.update(desktop.session.visible_videos(), desktop.client, mut window) {
		refresh = true
	}
	gui_catalog_shell_probe(mut catalog, window)
	gui_catalog_card_probe(mut catalog, window)
	gui_catalog_probe(mut catalog, window)
	if refresh { window.update_window() }
	mut context := window.context()
	context.ui_mode = !(desktop.watch_player.active() || desktop.account_job != none
		|| desktop.search_lookup.state.status == .loading || catalog.art.inflight || catalog.tiles.pending != '')
}

fn gui_catalog_probe(mut catalog GuiCatalog, win &gui.Window) {
	$if watch_ui_probe ? {
		mut player := catalog.desktop.watch_player
		if player.view.trace == none { return }
		if !catalog.logged_controls {
			mut coords := []int{}
			for id in ['catalog-query', 'catalog-keyword', 'catalog-results', 'catalog-tag',
				'catalog-sort', 'catalog-direction', 'catalog-previous', 'catalog-next'] {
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
				gui_catalog_metadata_probe('detail', video, win, mut player)
			}
		}
	}
}

fn gui_catalog_card_probe(mut catalog GuiCatalog, w &gui.Window) {
	$if watch_ui_probe ? {
		mut player := catalog.desktop.watch_player
		if player.view.trace == none || catalog.panel != .search { return }
		video := catalog.desktop.session.selected_video() or { app.Video{} }
		if viewport := w.find_layout_by_id('catalog-results') {
			view := 'results ${video.id} ${w.scroll_vertical_pct(catalog_result_scroll):.5f}'
			if view != catalog.view_probe {
				catalog.view_probe = view
				player.view.log('catalog-view ${view}')
			}
			mut cards := []string{}
			for item in catalog.desktop.session.visible_videos() {
				tile := w.find_layout_by_id('catalog-tile-' + item.id) or { continue }
				title := w.find_layout_by_id('catalog-title-' + item.id) or { continue }
				s := tile.shape
				t := title.shape
				if s.y >= viewport.shape.y && s.y + s.height <= viewport.shape.y + viewport.shape.height {
					cards << '${item.id} ${int(s.x + s.width / 2)} ${int(s.y + s.height / 2)} ${int(t.x + t.width / 2)} ${int(t.y + t.height / 2)}'
				}
			}
			fingerprint := cards.join('\n')
			if fingerprint != catalog.card_probe {
				catalog.card_probe = fingerprint
				player.view.log('catalog-cards ${cards.len}')
				for card in cards { player.view.log('catalog-card ${card}') }
				for item in catalog.desktop.session.visible_videos() {
					gui_catalog_metadata_probe('card-' + item.id, item, w, mut player)
				}
			}
		} else if catalog.request.kind == .resource && catalog.view_probe != 'detail ${video.id}' {
			catalog.view_probe = 'detail ${video.id}'
			player.view.log('catalog-view ${catalog.view_probe}')
			catalog.card_probe = ''
		}
	}
}
