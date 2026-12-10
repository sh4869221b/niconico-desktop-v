module main

import danmaku
import gg
import ui

struct PlayerComments {
mut:
	model         danmaku.Player
	frame         danmaku.Frame
	blocked       map[string]bool
	target        string
	position_ms   i64 = -1
	cursor        int = -2
	dirty         bool
	right_release bool
	setting_scroll bool
	recenter_follow bool
}

fn (view &PlayerComments) comment_panel(synthetic bool) &ui.Stack {
	mut list := ui.listbox(
		id:          'player-comments'
		item_height: 23
		text_size:   14
		scrollview:  true
		on_change:   view.select_comment
	)
	list.on_scroll_change = view.comment_list_scrolled
	return ui.column(
		spacing:  6
		widths:   ui.stretch
		heights:  [28.0, 32.0, ui.stretch, 22.0, 32.0]
		children: [
			ui.label(id: 'comments-heading', text: if synthetic { '合成コメント' } else { 'コメント' },
				text_size: 18, justify: ui.center_left),
			ui.button(id: 'comments-follow', text: '追従 ON', on_click: view.toggle_comment_follow),
			list,
			ui.label(id: 'comments-target', clipping: true, text_size: 13),
			ui.button(
				id:       'comments-block'
				text:     'このユーザーをNG'
				on_click: view.block_comment_user
			),
		]
	)
}

// The local Media Foundation probe uses generated comments.
fn synthetic_comments() !danmaku.Timeline {
	placements := ['naka', 'ue', 'shita']
	names := ['流れる', '上固定', '下固定']
	colors := ['white', 'yellow', 'cyan']
	mut rows := []string{cap: 60}
	for i in 0 .. 60 {
		kind := i % placements.len
		position := if i < 36 { 80 + i * 17 } else { 900 + (i - 36) * 78 }
		user := if i % 5 == 0 { 'fixture-A' } else { 'fixture-${i % 5 + 1}' }
		rows << '{"position_ms":${position},"user_key":"${user}","text":"夕景 ${names[kind]} ${
			i + 1:02}","commands":["${placements[kind]}","${colors[kind]}"]}'
	}
	return danmaku.decode_comments('[' + rows.join(',') + ']')
}

fn (mut view PlayerComments) set_comment_timeline(window &ui.Window, timeline danmaku.Timeline, follow bool) {
	view.model = danmaku.new_player(timeline)
	view.model.set_follow(follow)
	for key, _ in view.blocked {
		view.model.set_user_blocked(key, true) or { continue }
	}
	view.target = ''
	view.position_ms = -1
	view.frame = danmaku.Frame{}
	view.refresh_comments(window, true)
}

fn (mut view PlayerComments) refresh_comments(window &ui.Window, reset_scroll bool) {
	mut list := window.get_or_panic[ui.ListBox]('player-comments')
	offset := if reset_scroll { 0 } else { list.scrollview.offset_y }
	list.reset()
	list.selection = -1
	list.hovering = -1
	list.adj_width = 0
	list.adj_height = 0
	for i in 0 .. view.model.list_count() {
		comment := view.model.list_comment(i) or { continue }
		label := display_line(comment.text, 15)
		// For a scrollable ListBox, zero lets the viewport clip the full text.
		list.append_item(i.str(), '${f64(comment.position_ms) / 1000:4.2f}  ${label}', 0)
	}
	// Update the scrollbar once after the batch. The window's root layout
	// does not visit the standalone service player subwindow.
	list.adj_height = list.items.len * list.item_height
	window.update_layout()
	ui.scrollview_update(list)
	view.set_comment_scroll(mut list, offset)
	if !view.model.following() {
		list.selection = view.model.frame().list_cursor or { -1 }
	}
	view.cursor = -2
	view.dirty = false
}

fn (mut view PlayerComments) set_comment_scroll(mut list ui.ListBox, offset int) {
	view.setting_scroll = true
	list.scrollview.set(offset, .btn_y)
	view.setting_scroll = false
}

fn (mut view PlayerComments) comment_list_scrolled(widget ui.ScrollableWidget) {
	if view.setting_scroll || !view.model.following() {
		return
	}
	view.model.set_follow(false)
	if widget is ui.ListBox {
		view.model.select_list_row(widget.selection) or {}
	}
}

fn (mut view PlayerComments) toggle_comment_follow(_ &ui.Button) {
	if view.right_release {
		return
	}
	view.recenter_follow = !view.model.following()
	view.model.set_follow(view.recenter_follow)
	view.cursor = -2
	view.position_ms = -1
}

fn (mut view PlayerComments) select_comment(list &ui.ListBox) {
	// vlang/ui also publishes a generic click after a right release.
	if view.right_release {
		return
	}
	row := list.selected_item_at()
	if !view.model.following() {
		view.model.select_list_row(row) or { return }
	}
	comment := view.model.list_comment(row) or { return }
	view.target = comment.user_key
}

fn (mut view PlayerComments) target_comment_at(window &ui.Window, event ui.MouseEvent) {
	mut list := window.get_or_panic[ui.ListBox]('player-comments')
	scroll := list.scrollview
	x, y := scroll.orig_xy()
	width := scroll.width - if scroll.active_y { ui.scrollbar_size } else { 0 }
	height := scroll.height - if scroll.active_x { ui.scrollbar_size } else { 0 }
	if event.x < x || event.x >= x + width || event.y < y || event.y >= y + height {
		return
	}
	view.target = ''
	row := (event.y - y + scroll.offset_y) / list.item_height
	comment := view.model.list_comment(row) or { return }
	view.target = comment.user_key
	if !view.model.following() {
		view.model.select_list_row(row) or { return }
		list.selection = row
	}
}

fn (mut view PlayerComments) block_comment_user(_ &ui.Button) {
	key := view.target
	if key == '' || view.right_release {
		return
	}
	view.model.set_user_blocked(key, true) or { return }
	view.blocked[key] = true
	view.target = ''
	view.dirty = true
	view.position_ms = -1
}

fn (mut view PlayerComments) tick_comments(window &ui.Window, now_ns i64) danmaku.Frame {
	position_ms := now_ns / 1_000_000
	if view.position_ms != position_ms {
		view.frame = view.model.seek(position_ms)
		view.position_ms = position_ms
	}
	frame := view.frame
	// Follow OFF leaves the toolkit selection and scroll offset to the user.
	if view.model.following() {
		row := frame.list_cursor or { -1 }
		if row != view.cursor || view.recenter_follow {
			mut list := window.get_or_panic[ui.ListBox]('player-comments')
			if list.scrollview.dragging != 0 {
				return frame
			}
			view.cursor = row
			list.selection = row
			scroll := list.scrollview
			top := if row < 0 { 0 } else { row * list.item_height }
			bottom := top + list.item_height
			viewport := scroll.height - if scroll.active_x { ui.scrollbar_size } else { 0 }
			if view.recenter_follow || top < scroll.offset_y {
				view.set_comment_scroll(mut list, top)
			} else if row >= 0 && bottom > scroll.offset_y + viewport {
				view.set_comment_scroll(mut list, bottom - viewport)
			}
			view.recenter_follow = false
		}
	}
	return frame
}

fn (view &PlayerComments) show_comment_controls(window &ui.Window) {
	mut follow := window.get_or_panic[ui.Button]('comments-follow')
	follow.disabled = view.model.list_count() == 0
	label := if view.model.following() { '追従 ON' } else { '再生位置に追従' }
	if follow.text != label {
		// set_text remeasures the button to its text. Keep its layout allocation.
		width, height := follow.width, follow.height
		follow.set_text(label)
		follow.width = width
		follow.height = height
	}
	mut block := window.get_or_panic[ui.Button]('comments-block')
	block.disabled = view.target == ''
	mut target := window.get_or_panic[ui.Label]('comments-target')
	text := if view.target != '' {
		'選択した投稿者: ${view.target}'
	} else if view.model.list_count() > 0 {
		'行を選択または右クリック'
	} else {
		'表示できるコメントはありません'
	}
	if target.text != text {
		target.set_text(text)
	}
}

fn draw_danmaku(window &ui.Window, rect gg.Rect, active []danmaku.ActiveComment) {
	pitch := int(rect.height) / danmaku.max_active_comments
	if active.len == 0 || pitch < 10 {
		return
	}
	g := window.get_ui().gg
	g.scissor_rect(int(rect.x), int(rect.y), int(rect.width), int(rect.height))
	for entry in active {
		style := entry.comment.style
		if style.placement == .scrolling && entry.age_ms == 0 {
			continue
		}
		slot := match style.placement {
			.top { entry.lane }
			.scrolling { danmaku.top_lanes + entry.lane }
			.bottom { danmaku.top_lanes + danmaku.scrolling_lanes + entry.lane }
		}

		size := min_int(pitch - 2, match style.size {
			.small { 14 }
			.medium { 19 }
			.big { 24 }
		})
		color := gg.rgb(u8(style.rgb >> 16), u8(style.rgb >> 8), u8(style.rgb))
		text := entry.comment.text
		mut x := int(rect.x + rect.width / 2)
		align := if style.placement == .scrolling { gg.HorizontalAlign.left } else { .center }
		g.set_text_cfg(size: size, color: color, align: align)
		if style.placement == .scrolling {
			width := g.text_width(text)
			x = int(rect.x + rect.width) - int(entry.progress() * (int(rect.width) + width))
		}
		y := int(rect.y) + slot * pitch + (pitch - size) / 2
		g.draw_text_default(x, y, text)
	}
	width, height := window.size()
	g.scissor_rect(0, 0, width, height)
}
