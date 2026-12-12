module main

import encoding.utf8
import gui
import sokol.sapp

$if windows && amd64 {
	#flag -limm32
	#flag -lcomctl32
	#include "@DIR/gui_query_ime.h"

	fn C.nico_ime_attach(voidptr, voidptr, fn (voidptr, int, &u16, int, int) bool, fn (voidptr, int, voidptr) bool) bool
	fn C.nico_ime_position(voidptr)
	fn C.nico_ime_bounds(voidptr, int, int, int, int, int, int, int, int, int) bool
	fn C.nico_ime_cancel(voidptr)

	fn gui_catalog_attach_ime(mut window gui.Window) {
		if !C.nico_ime_attach(sapp.win32_get_hwnd(), window, gui_catalog_ime_message, gui_catalog_ime_locate) {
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
		if action == C.NICO_IME_CLEAR {
			if catalog.ime_active {
				catalog.ime_active = false
				w.inline_ime_update(catalog.input, '', 0)
			}
			return true
		}
		if !gui_catalog_ime_target(w) { return false }
		if action == C.NICO_IME_TARGET { return true }
		catalog.ime_active = true
		if action == C.NICO_IME_PLACE {
			gui_catalog_position_ime(mut w)
			return true
		}
		text := if units > 0 { unsafe { string_from_wide2(buffer, units) } } else { '' }
		if !utf8.validate_str(text) || text.contains('\x00') { return false }
		if action == C.NICO_IME_RESULT {
			w.inline_ime_commit(text)
		} else {
			w.inline_ime_update(catalog.input, text, cursor)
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
		C.nico_ime_position(hwnd)
	}

	fn gui_catalog_ime_locate(data voidptr, at int, bounds voidptr) bool {
		mut w := unsafe { &gui.Window(data) }
		if !gui_catalog_ime_target(w) { return false }
		caret := w.inline_ime_caret(at) or { return false }
		field := w.find_layout_by_id('catalog-query') or { return false }
		shape := field.shape
		width, height := w.window_size()
		return C.nico_ime_bounds(bounds, int(caret.x), int(caret.y), int(caret.height),
			width, height, int(shape.x), int(shape.y), int(shape.width), int(shape.height))
	}
}
