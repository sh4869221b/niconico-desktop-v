module main

import encoding.utf8
import gui
import sokol.sapp

$if windows && amd64 {
	#flag -limm32
	#flag -lcomctl32
	#include "@DIR/gui_query_ime.h"

	fn C.nico_ime_attach(voidptr, voidptr, fn (voidptr, int, &u16, int, int) bool) bool
	fn C.nico_ime_position(voidptr, int, int, int, int, int)
	fn C.nico_ime_cancel(voidptr)

	fn gui_catalog_attach_ime(mut window gui.Window) {
		if !C.nico_ime_attach(sapp.win32_get_hwnd(), window, gui_catalog_ime_message) {
			eprintln('検索欄の IME 表示を初期化できませんでした。')
		}
	}

	fn gui_catalog_ime_target(w &gui.Window) bool {
		catalog := w.state[GuiCatalog]()
		return catalog.ready && catalog.panel == .search && w.is_focus(101)
	}

	// Called on the window thread. Copy IMM's UTF-16 before the native handler returns.
	fn gui_catalog_ime_message(data voidptr, action int, buffer &u16, units int, cursor int) bool {
		mut w := unsafe { &gui.Window(data) }
		mut catalog := w.state[GuiCatalog]()
		if action == 3 {
			if catalog.ime_active {
				catalog.ime_active = false
				w.inline_ime_update(catalog.input, '', 0)
			}
			return true
		}
		if !gui_catalog_ime_target(w) { return false }
		if action == 0 { return true }
		catalog.ime_active = true
		if action == 4 {
			gui_catalog_position_ime(mut w)
			return true
		}
		text := if units > 0 { unsafe { string_from_wide2(buffer, units) } } else { '' }
		if !utf8.validate_str(text) || text.contains('\x00') { return false }
		if action == 2 {
			w.inline_ime_commit(text)
		} else {
			// The Windows offset counts UTF-16 units. VGlyph uses UTF-8 byte indices.
			mut bytes := 0
			mut offset := 0
			for ch in text.runes_iterator() {
				offset += if ch > 0xffff { 2 } else { 1 }
				if offset > cursor { break }
				bytes += ch.length_in_bytes()
			}
			w.inline_ime_update(catalog.input, text, bytes)
		}
		return true
	}

	fn gui_catalog_position_ime(mut w gui.Window) {
		if !w.state[GuiCatalog]().ime_active { return }
		hwnd := sapp.win32_get_hwnd()
		if !gui_catalog_ime_target(w) {
			C.nico_ime_cancel(hwnd)
			return
		}
		caret := w.inline_ime_caret() or { return }
		width, height := w.window_size()
		C.nico_ime_position(hwnd, int(caret.x), int(caret.y), int(caret.height), width, height)
	}
}
