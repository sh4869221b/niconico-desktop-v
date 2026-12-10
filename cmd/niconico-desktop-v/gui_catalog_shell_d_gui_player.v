module main

import app
import gui
import librarymodel
import math
import niconico
import os
import playback
import time

enum CatalogPanel {
	search
	saved
	bookmarks
	links
	settings
}

const catalog_library_focus = u32(123)
const catalog_library_scroll = u32(124)

struct CatalogSearchView {
	session     app.Session
	input       string
	request     LookupRequest
	status      app.LookupStatus
	scroll      f32
	offset      int
	next_offset ?int
	total       i64
	sort_index  int
	direction   niconico.SortDirection
}

fn gui_catalog_panel_button(catalog &GuiCatalog, panel CatalogPanel, focus u32, text string,
	id string) gui.View {
	enabled := catalog.panel != panel || (panel == .search && catalog.previous_search != none)
	return gui_catalog_button(id, focus, text, enabled,
		fn [panel, focus] (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
			mut state := w.state[GuiCatalog]()
			if panel in [.saved, .bookmarks] {
				state.desktop.library.message = ''
				gui_catalog_show_library(mut state, panel, mut w)
			} else {
				state.panel = panel
				$if windows && amd64 {
					if panel == .settings {
						state.ffmpeg_gpu_choices = playback.ffmpeg_dxgi_choices() or { []string{} }
					}
				}
				if panel == .search {
					had_results := state.previous_search != none
					gui_catalog_restore_search(mut state)
					w.set_id_focus(if had_results { catalog_result_focus } else { u32(101) })
				} else if gui_catalog_has_account(state) {
					w.set_id_focus(120)
				} else {
					w.set_id_focus(focus)
				}
			}
		})
}

fn gui_catalog_show_library(mut catalog GuiCatalog, panel CatalogPanel, mut w gui.Window) {
	catalog.panel = panel
	catalog.library_cursor = 0
	w.scroll_vertical_to(catalog_library_scroll, 0)
	w.set_id_focus(catalog_library_focus)
}

fn gui_catalog_restore_search(mut catalog GuiCatalog) {
	if search := catalog.previous_search {
		catalog.previous_search = none
		mut desktop := catalog.desktop
		desktop.search_lookup.cancel()
		desktop.library.message = ''
		catalog.input = search.input
		desktop.library.sort_index = search.sort_index
		desktop.library.direction = search.direction
		if search.status == .loading {
			gui_catalog_submit(mut catalog, search.request)
			return
		}
		desktop.session = search.session
		desktop.total = search.total
		desktop.search_lookup.state.status = search.status
		desktop.player_error = false
		catalog.request = search.request
		catalog.next_offset = search.next_offset
		catalog.offset = search.offset
		catalog.status = search.status
		catalog.restore_scroll = search.scroll
		gui_catalog_update_art(mut catalog)
	}
}

fn gui_catalog_shell_key(e &gui.Event, mut w gui.Window) {
	mut state := w.state[GuiCatalog]()
	gui_catalog_tile_input(mut state, e, mut w)
	if e.typ != .key_down { return }
	gui_catalog_card_key(mut state, e, mut w)
	if e.key_code == .l && e.modifiers == .ctrl {
		state.panel = .search
		w.set_id_focus(101)
	} else if e.key_code == .escape && state.panel != .search {
		state.panel = .search
		w.set_id_focus(101)
	} else if e.key_code == .left && e.modifiers == .alt && state.previous_search != none {
		state.panel = .search
		gui_catalog_restore_search(mut state)
		w.set_id_focus(catalog_result_focus)
	}
}

fn gui_catalog_has_account(catalog &GuiCatalog) bool {
	if catalog.account_fixture { return true }
	$if windows && amd64 && official_signin ? {
		return !catalog.desktop.service_probe && !catalog.desktop.fixture
	}
	return false
}

fn gui_catalog_account_text(catalog &GuiCatalog) string {
	if catalog.desktop.account_job != none {
		return if catalog.account_kind in [.sign_in, .settings] {
			'公式アカウント画面を表示中…'
		} else {
			'ログイン確認中…'
		}
	}
	return account_status_text(catalog.desktop.account.status, catalog.account_error)
}

fn gui_catalog_account_button(catalog &GuiCatalog, id string, focus u32, text string,
	kind AccountJobKind) gui.View {
	return gui_catalog_button(id, focus, text, catalog.desktop.account_job == none,
		fn [kind] (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
			mut state := w.state[GuiCatalog]()
			gui_catalog_account(mut state, kind)
		})
}

fn gui_catalog_settings(catalog &GuiCatalog, win &gui.Window) gui.View {
	color := gui.theme().text_style.color
	mut items := [
		gui_japanese('設定', 24, color),
		gui_japanese('アカウント', 19, color),
		gui_japanese(gui_catalog_account_text(catalog), 16, color),
	]
	if gui_catalog_has_account(catalog) {
		items << gui.row(
			sizing:  gui.fill_fit
			padding: gui.padding_none
			spacing: 8
			content: [
				gui_catalog_account_button(catalog, 'catalog-signin', 120, '公式ログイン', .preflight_sign_in),
				gui_catalog_account_button(catalog, 'catalog-account', 121, '公式アカウント設定', .settings),
				gui_catalog_account_button(catalog, 'catalog-recheck', 122, 'ログイン状態を再確認', .recheck),
			]
		)
	}
	items << gui_japanese('再生方式', 19, color)
		items << gui_japanese(catalog.desktop.watch_player.preference.name(), 16, color)
	$if windows && amd64 {
		items << gui.input(
			id: 'catalog-ffmpeg-path'
			id_focus: 130
			sizing: gui.fill_fixed
			height: 39
			text: catalog.ffmpeg_input
			placeholder: 'インストール済み ffmpeg.exe の絶対パス'
			read_text: fn (w &gui.Window) string { return w.state[GuiCatalog]().ffmpeg_input }
			on_text_changed: fn (_ &gui.Layout, text string, mut w gui.Window) {
				mut state := w.state[GuiCatalog]()
				state.ffmpeg_input = text
			}
		)
		items << gui.row(
			sizing: gui.fill_fit
			spacing: 8
			content: [
				gui_catalog_backend_button('catalog-backend-mf', 131, 'Media Foundation を使う', .mf),
				gui_catalog_backend_button('catalog-backend-ffmpeg', 132, 'FFmpeg CPU を使う', .ffmpeg_cpu),
			]
		)
		items << win.select(
			id: 'catalog-ffmpeg-gpu-adapter'
			id_focus: 133
			select: if catalog.ffmpeg_gpu_input in catalog.ffmpeg_gpu_choices { [catalog.ffmpeg_gpu_input] } else { []string{} }
			options: catalog.ffmpeg_gpu_choices
			placeholder: if catalog.ffmpeg_gpu_choices.len == 0 { '使用できる一意な GPU がありません' } else { 'D3D11VA アダプター' }
			on_select: fn (values []string, mut _ gui.Event, mut w gui.Window) {
				mut state := w.state[GuiCatalog]()
				state.ffmpeg_gpu_input = if values.len == 1 { values[0] } else { '' }
				w.update_window()
			}
		)
		items << gui_catalog_backend_button('catalog-backend-ffmpeg-gpu', 134, 'FFmpeg D3D11VA を使う', .ffmpeg_gpu)
		items << gui_japanese(catalog.playback_settings_message, 16, color)
	}
	return gui.column(
		sizing:  gui.fill_fill
		spacing: 12
		padding: gui.Padding{10, 10, 10, 10}
		content: items
	)
}

enum CatalogPlaybackEngine {
	mf
	ffmpeg_cpu
	ffmpeg_gpu
}

fn gui_catalog_backend_button(id string, focus u32, label string, engine CatalogPlaybackEngine) gui.View {
	return gui_catalog_button(id, focus, label, true, fn [engine] (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
		mut state := w.state[GuiCatalog]()
		store := state.desktop.library.store or {
			state.playback_settings_message = '再生方式を保存できません。'
			w.update_window()
			return
		}
		ffmpeg := engine != .mf
		if engine == .ffmpeg_gpu {
			$if windows && amd64 {
				state.ffmpeg_gpu_choices = playback.ffmpeg_dxgi_choices() or { []string{} }
				if state.ffmpeg_gpu_input !in state.ffmpeg_gpu_choices {
					state.playback_settings_message = '一覧から使用する GPU アダプターを選んでください。'
					w.update_window()
					return
				}
			} $else {
				return
			}
		}
		preference := librarymodel.PlaybackPreferences{
			ffmpeg: ffmpeg
			ffmpeg_path: state.ffmpeg_input.trim_space()
			ffmpeg_gpu_adapter: if engine == .ffmpeg_gpu { state.ffmpeg_gpu_input } else { '' }
		}
		store.save_playback_preferences(preference) or {
			state.playback_settings_message = if ffmpeg { 'ffmpeg.exe の絶対パスを入力してください。' } else { '再生方式を保存できません。' }
			w.update_window()
			return
		}
		state.desktop.watch_player.preference = preference
		state.playback_settings_message = '保存しました。次の動画から使用します。'
		state.desktop.watch_player.view.log(match engine {
			.ffmpeg_gpu { 'catalog-playback-saved ffmpeg-d3d11va' }
			.ffmpeg_cpu { 'catalog-playback-saved ffmpeg' }
			.mf { 'catalog-playback-saved media-foundation' }
		})
		w.update_window()
	})
}

fn gui_catalog_save(mut catalog GuiCatalog) {
	mut desktop := catalog.desktop
	desktop.library.remember_search(librarymodel.SearchKey{
		text:      catalog.input.trim(' \t\r\n　')
		mode:      if desktop.session.mode == .tag { .exact_tag } else { .keyword }
		sort:      search_sorts[desktop.library.sort_index]
		direction: desktop.library.direction
	})
}

fn gui_catalog_library_rows(catalog &GuiCatalog) []gui.ListBoxOption {
	mut rows := []gui.ListBoxOption{}
	if catalog.panel == .saved {
		for i, entry in catalog.desktop.library.snapshot.searches {
			rows << gui.list_box_option(i.str(), saved_search_label(entry.key, 48), '')
		}
	} else if catalog.panel == .bookmarks {
		for i, entry in catalog.desktop.library.snapshot.bookmarks {
			rows << gui.list_box_option(i.str(), bookmark_label(entry), '')
		}
	} else {
		for i, target in catalog.description_links {
			rows << gui.list_box_option(i.str(), resource_label(target), '')
		}
	}
	return rows
}

fn gui_catalog_bookmark_input(catalog &GuiCatalog) gui.View {
	return gui.row(
		sizing:  gui.fill_fit
		spacing: 8
		padding: gui.padding_none
		content: [
			gui.input(
				id:              'catalog-bookmark-url'
				id_focus:        127
				sizing:          gui.fill_fixed
				height:          37
				text:            catalog.bookmark_input
				placeholder:     'マイリスト・投稿者・シリーズの公式 URL'
				read_text:       fn (w &gui.Window) string {
					return w.state[GuiCatalog]().bookmark_input
				}
				on_text_changed: fn (_ &gui.Layout, text string, mut w gui.Window) {
					mut state := w.state[GuiCatalog]()
					state.bookmark_input = text
				}
			),
			gui_catalog_button('catalog-bookmark-save', 128, '登録',
				catalog.desktop.library.store != none,
				fn (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
					mut state := w.state[GuiCatalog]()
					if state.desktop.library.remember_bookmark(state.bookmark_input) {
						state.bookmark_input = ''
						gui_catalog_show_library(mut state, .bookmarks, mut w)
					}
				}),
		]
	)
}

fn gui_catalog_library(catalog &GuiCatalog, mut w gui.Window) gui.View {
	data := gui_catalog_library_rows(catalog)
	color := gui.theme().text_style.color
	title := if catalog.panel == .saved {
		'保存検索'
	} else if catalog.panel == .bookmarks {
		'登録一覧'
	} else {
		'概要欄リンク'
	}
	mut contents := [gui_japanese(title, 24, color)]
	if catalog.panel == .bookmarks {
		contents << gui_catalog_bookmark_input(catalog)
	}
	notice := catalog.desktop.library.message
	if data.len == 0 && notice == '' {
		contents << gui_japanese('表示する項目がありません', 16, color)
	}
	if notice != '' {
		contents << gui_japanese(notice, 16, color)
	}
	if data.len > 0 {
		_, height := w.window_size()
		contents << w.list_box(
			id:           'catalog-library-rows'
			id_scroll:    catalog_library_scroll
			height:       height - if catalog.panel == .bookmarks { f32(216) } else { f32(154) }
			sizing:       gui.fill_fill
			text_style:   gui.TextStyle{ family: 'Noto Sans CJK JP', size: 16 }
			selected_ids: [catalog.library_cursor.str()]
			data:         data
			on_select:    fn (ids []string, mut _ gui.Event, mut window gui.Window) {
				if ids.len > 0 {
					gui_catalog_activate_library(ids[0].int(), mut window)
				}
			}
		)
	}
	return gui.column(
		id:         if catalog.panel == .saved {
			'catalog-saved-panel'
		} else if catalog.panel == .bookmarks {
			'catalog-bookmarks-panel'
		} else {
			'catalog-links-panel'
		}
		id_focus:   catalog_library_focus
		on_keydown: gui_catalog_library_key
		sizing:     gui.fill_fill
		spacing:    10
		padding:    gui.Padding{10, 10, 10, 10}
		content:    contents
	)
}

// Keep keyboard selection on the enclosing panel as the list recycles its rows.
fn gui_catalog_library_key(_ &gui.Layout, mut e gui.Event, mut w gui.Window) {
	mut state := w.state[GuiCatalog]()
	last := if state.panel == .saved {
		state.desktop.library.snapshot.searches.len - 1
	} else if state.panel == .bookmarks {
		state.desktop.library.snapshot.bookmarks.len - 1
	} else {
		state.description_links.len - 1
	}
	if last < 0 { return }
	key := e.key_code
	if key == .enter || key == .kp_enter || key == .space {
		if !e.key_repeat { gui_catalog_activate_library(state.library_cursor, mut w) }
	} else if key == .down {
		state.library_cursor = math.min(last, state.library_cursor + 1)
	} else if key == .up {
		state.library_cursor = math.max(0, state.library_cursor - 1)
	} else if key == .home {
		state.library_cursor = 0
	} else if key == .end {
		state.library_cursor = last
	} else {
		return
	}
	if state.panel != .search && last > 0 {
		w.scroll_vertical_to_pct(catalog_library_scroll, f32(state.library_cursor) / f32(last))
	}
	e.is_handled = true
}

fn gui_catalog_activate_library(index int, mut w gui.Window) {
	mut state := w.state[GuiCatalog]()
	if index < 0 { return }
	if state.panel == .saved {
		gui_catalog_open_saved(mut state, index)
	} else if state.panel == .links {
		if index >= state.description_links.len { return }
		gui_catalog_open_destination(mut state, state.description_links[index])
	} else if state.panel == .bookmarks {
		bookmarks := state.desktop.library.snapshot.bookmarks
		if index >= bookmarks.len { return }
		gui_catalog_open_destination(mut state, bookmarks[index].target)
	}
	if state.panel == .search {
		// The Win32 character event for Enter follows the key event.
		w.set_id_focus(catalog_result_focus)
	}
}

fn gui_catalog_open_destination(mut catalog GuiCatalog, target niconico.Resource) {
	mut desktop := catalog.desktop
	if target.kind != .video && !desktop.fixture {
		desktop.library.message = 'この登録先の公開一覧には未対応です'
		return
	}
	if catalog.previous_search == none {
		catalog.previous_search = CatalogSearchView{
			session:     desktop.session
			input:       catalog.input
			request:     catalog.request
			status:      catalog.status
			scroll:      catalog.search_scroll
			offset:      catalog.offset
			next_offset: catalog.next_offset
			total:       desktop.total
			sort_index:  desktop.library.sort_index
			direction:   desktop.library.direction
		}
	}
	catalog.panel = .search
	desktop.library.message = ''
	gui_catalog_submit(mut catalog, LookupRequest{ kind: .resource, target: target })
}

fn gui_catalog_open_saved(mut catalog GuiCatalog, index int) {
	mut desktop := catalog.desktop
	if index < 0 || index >= desktop.library.snapshot.searches.len { return }
	key := desktop.library.snapshot.searches[index].key
	sort := search_sorts.index(key.sort)
	if sort < 0 || sort == search_sorts.len - 1 {
		desktop.library.message = 'この並び順での検索は利用できません'
		return
	}
	query := key.query() or {
		desktop.library.message = '保存した検索条件を読み込めません'
		return
	}
	catalog.input = key.text
	catalog.previous_search = none
	desktop.library.sort_index = sort
	desktop.library.direction = key.direction
	desktop.library.message = ''
	desktop.session.mode = if key.mode == .exact_tag { .tag } else { .keyword }
	catalog.panel = .search
	gui_catalog_submit(mut catalog, LookupRequest{
		query: niconico.SearchQuery{ ...query, limit: catalog_page_size }
	})
}

fn catalog_account_fixture(desktop &Desktop) bool {
	$if watch_ui_probe ? {
		return desktop.service_probe && os.getenv('NICO_CATALOG_TEST_ACCOUNT') == '1'
	}
	return false
}

fn gui_catalog_request_account_fixture(mut desktop Desktop, kind AccountJobKind) {
	$if watch_ui_probe ? {
		ticket := desktop.account.invalidate()
		job := chan AccountResult{cap: 1}
		desktop.account_job = job
		spawn catalog_account_fixture_job(ticket, kind, job)
	}
}

fn catalog_account_fixture_job(ticket u64, kind AccountJobKind, job chan AccountResult) {
	time.sleep(80 * time.millisecond)
	// A closed sign-in window yields signed-out. Rechecking while offline yields
	// unavailable. The fixture neither invokes WebView2 nor supplies credentials.
	job <- AccountResult{
		ticket: ticket
		kind:   kind
		status: if kind == .recheck { .unavailable } else { .signed_out }
	}
}

fn gui_catalog_shell_probe(mut catalog GuiCatalog, w &gui.Window) {
	$if watch_ui_probe ? {
		mut player := catalog.desktop.watch_player
		if !catalog.desktop.service_probe || player.view.trace == none { return }
		mut lines := []string{}
		for id in ['catalog-back', 'catalog-saved', 'catalog-settings', 'catalog-save', 'catalog-signin',
			'catalog-account', 'catalog-recheck', 'catalog-saved-panel', 'catalog-bookmarks',
			'catalog-bookmarks-panel', 'catalog-bookmark-url', 'catalog-bookmark-save', 'catalog-links',
			'catalog-links-panel', 'catalog-ffmpeg-path', 'catalog-backend-mf', 'catalog-backend-ffmpeg'] {
			if layout := w.find_layout_by_id(id) {
				shape := layout.shape
				x := int(shape.x + shape.width / 2)
				y := int(if id == 'catalog-saved-panel' {
					shape.y + 67
				} else {
					shape.y + shape.height / 2
				})
				lines << 'catalog-shell-control ${id} ${x} ${y}'
			}
		}
		if video := catalog.desktop.session.selected_video() {
			lines << 'catalog-library-video ${video.id} ${catalog.desktop.last_viewed_text(video)}'
		}
		lines << 'catalog-library-state ${catalog.desktop.library.snapshot.bookmarks.len} ${catalog.desktop.library.message}'
		lines << 'catalog-shell ${catalog.panel} ${catalog.desktop.account.status} ${catalog.desktop.account_job != none} ${catalog.desktop.library.snapshot.searches.len} ${catalog.desktop.backend}'
		probe := lines.join('\n')
		if probe != catalog.shell_probe {
			catalog.shell_probe = probe
			for line in lines { player.view.log(line) }
		}
	}
}
