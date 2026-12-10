module main

import gui
import librarymodel
import math
import niconico
import os
import time

enum CatalogPanel {
	search
	saved
	settings
}

const catalog_saved_focus = u32(123)

fn gui_catalog_panel_button(catalog &GuiCatalog, panel CatalogPanel, focus u32, text string,
	id string) gui.View {
	return gui_catalog_button(id, focus, text, catalog.panel != panel,
		fn [panel, focus] (_ &gui.Layout, mut _ gui.Event, mut w gui.Window) {
			mut state := w.state[GuiCatalog]()
			state.panel = panel
			if panel == .saved && state.desktop.library.snapshot.searches.len > 0 {
				state.saved_cursor = 0
				w.scroll_vertical_to(124, 0)
				w.set_id_focus(catalog_saved_focus)
			} else if panel == .settings && gui_catalog_has_account(state) {
				w.set_id_focus(120)
			} else if panel == .search {
				w.set_id_focus(101)
			} else {
				w.set_id_focus(focus)
			}
		})
}

fn gui_catalog_shell_key(e &gui.Event, mut w gui.Window) {
	mut state := w.state[GuiCatalog]()
	if state.panel != .search && e.typ == .key_down && e.key_code == .escape {
		state.panel = .search
		w.set_id_focus(101)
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

fn gui_catalog_settings(catalog &GuiCatalog) gui.View {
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
	items << gui_japanese(catalog.desktop.backend_factory.name(), 16, color)
	return gui.column(
		sizing:  gui.fill_fill
		spacing: 12
		padding: gui.Padding{10, 10, 10, 10}
		content: items
	)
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

fn gui_catalog_saved(catalog &GuiCatalog, mut w gui.Window) gui.View {
	searches := catalog.desktop.library.snapshot.searches
	color := gui.theme().text_style.color
	mut contents := [gui_japanese('保存検索', 24, color)]
	if searches.len == 0 {
		message := if catalog.desktop.library.store == none {
			catalog.desktop.library.message
		} else {
			'保存した検索条件はありません'
		}
		contents << gui_japanese(message, 16, color)
	} else {
		_, height := w.window_size()
		mut data := []gui.ListBoxOption{cap: searches.len}
		for i, entry in searches {
			data << gui.list_box_option(i.str(), saved_search_label(entry.key, 48), '')
		}
		contents << w.list_box(
			id:           'catalog-saved-rows'
			id_scroll:    124
			height:       height - 154
			sizing:       gui.fill_fill
			text_style:   gui.TextStyle{ family: 'Noto Sans CJK JP', size: 16 }
			selected_ids: [catalog.saved_cursor.str()]
			data:         data
			on_select:    fn (ids []string, mut _ gui.Event, mut window gui.Window) {
				if ids.len == 0 { return }
				mut state := window.state[GuiCatalog]()
				gui_catalog_open_saved(mut state, ids[0].int())
				if state.panel == .search {
					window.set_id_focus(catalog_result_focus)
				}
			}
		)
		if catalog.desktop.library.message != '' {
			contents << gui_japanese(catalog.desktop.library.message, 16, color)
		}
	}
	return gui.column(
		id:         'catalog-saved-panel'
		id_focus:   catalog_saved_focus
		on_keydown: gui_catalog_saved_key
		sizing:     gui.fill_fill
		spacing:    10
		padding:    gui.Padding{10, 10, 10, 10}
		content:    contents
	)
}

// Keep keyboard selection on the enclosing panel as the list recycles its rows.
fn gui_catalog_saved_key(_ &gui.Layout, mut e gui.Event, mut w gui.Window) {
	mut state := w.state[GuiCatalog]()
	last := state.desktop.library.snapshot.searches.len - 1
	if last < 0 { return }
	key := e.key_code
	if key == .enter || key == .kp_enter || key == .space {
		if !e.key_repeat {
			gui_catalog_open_saved(mut state, state.saved_cursor)
			if state.panel == .search {
				// Win32 also emits a character event for Enter after the key event.
				// Move to the results so it does not submit the restored query again.
				w.set_id_focus(catalog_result_focus)
			}
		}
	} else if key == .down {
		state.saved_cursor = math.min(last, state.saved_cursor + 1)
	} else if key == .up {
		state.saved_cursor = math.max(0, state.saved_cursor - 1)
	} else if key == .home {
		state.saved_cursor = 0
	} else if key == .end {
		state.saved_cursor = last
	} else {
		return
	}
	if state.panel == .saved && last > 0 {
		w.scroll_vertical_to_pct(124, f32(state.saved_cursor) / f32(last))
	}
	e.is_handled = true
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
			'catalog-account', 'catalog-recheck', 'catalog-saved-panel'] {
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
		lines << 'catalog-shell ${catalog.panel} ${catalog.desktop.account.status} ${catalog.desktop.account_job != none} ${catalog.desktop.library.snapshot.searches.len} ${catalog.desktop.backend}'
		probe := lines.join('\n')
		if probe != catalog.shell_probe {
			catalog.shell_probe = probe
			for line in lines { player.view.log(line) }
		}
	}
}
