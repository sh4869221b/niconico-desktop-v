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

fn (view &PlayerView) comment_panel(synthetic bool) &ui.Stack {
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

// Only the moving HLS fixtures have comments. Both sets are generated locally.
fn synthetic_comments(item PlayerSelection) !danmaku.Timeline {
	if !item.fixture || item.id !in ['demo-005', 'demo-006'] {
		return danmaku.Timeline{}
	}
	prefix := if item.id == 'demo-005' { '夕景' } else { '朝景' }
	placements := ['naka', 'ue', 'shita']
	names := ['流れる', '上固定', '下固定']
	colors := ['white', 'yellow', 'cyan']
	mut rows := []string{cap: 60}
	for i in 0 .. 60 {
		kind := i % placements.len
		position := if i < 36 { 80 + i * 17 } else { 900 + (i - 36) * 78 }
		user := if i % 5 == 0 { 'fixture-A' } else { 'fixture-${i % 5 + 1}' }
		rows << '{"position_ms":${position},"user_key":"${user}","text":"${prefix} ${names[kind]} ${
			i + 1:02}","commands":["${placements[kind]}","${colors[kind]}"]}'
	}
	return danmaku.decode_comments('[' + rows.join(',') + ']')
}

fn (mut view PlayerView) load_comments(window &ui.Window, item PlayerSelection) {
	follow := view.comments.model.following()
	timeline := synthetic_comments(item) or { danmaku.Timeline{} }
	view.set_comment_timeline(window, timeline, follow)
}

fn (mut view PlayerView) set_comment_timeline(window &ui.Window, timeline danmaku.Timeline, follow bool) {
	view.comments.model = danmaku.new_player(timeline)
	view.comments.model.set_follow(follow)
	for key, _ in view.comments.blocked {
		view.comments.model.set_user_blocked(key, true) or { continue }
	}
	view.comments.target = ''
	view.comments.position_ms = -1
	view.comments.frame = danmaku.Frame{}
	view.refresh_comments(window, true)
}

fn (mut view PlayerView) refresh_comments(window &ui.Window, reset_scroll bool) {
	mut list := window.get_or_panic[ui.ListBox]('player-comments')
	offset := if reset_scroll { 0 } else { list.scrollview.offset_y }
	list.reset()
	list.selection = -1
	list.hovering = -1
	list.adj_width = 0
	list.adj_height = 0
	for i in 0 .. view.comments.model.list_count() {
		comment := view.comments.model.list_comment(i) or { continue }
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
	if !view.comments.model.following() {
		list.selection = view.comments.model.frame().list_cursor or { -1 }
	}
	view.comments.cursor = -2
	view.comments.dirty = false
}

fn (mut view PlayerView) set_comment_scroll(mut list ui.ListBox, offset int) {
	view.comments.setting_scroll = true
	list.scrollview.set(offset, .btn_y)
	view.comments.setting_scroll = false
}

fn (mut view PlayerView) comment_list_scrolled(widget ui.ScrollableWidget) {
	if view.comments.setting_scroll || !view.comments.model.following() {
		return
	}
	view.comments.model.set_follow(false)
	if widget is ui.ListBox {
		view.comments.model.select_list_row(widget.selection) or {}
	}
}

fn (mut view PlayerView) toggle_comment_follow(_ &ui.Button) {
	if view.comments.right_release {
		return
	}
	view.comments.recenter_follow = !view.comments.model.following()
	view.comments.model.set_follow(view.comments.recenter_follow)
	view.comments.cursor = -2
	view.comments.position_ms = -1
}

fn (mut view PlayerView) select_comment(list &ui.ListBox) {
	// vlang/ui also publishes a generic click after a right release.
	if view.comments.right_release {
		return
	}
	row := list.selected_item_at()
	if !view.comments.model.following() {
		view.comments.model.select_list_row(row) or { return }
	}
	comment := view.comments.model.list_comment(row) or { return }
	view.comments.target = comment.user_key
}

fn (mut view PlayerView) target_comment_at(window &ui.Window, event ui.MouseEvent) {
	mut list := window.get_or_panic[ui.ListBox]('player-comments')
	scroll := list.scrollview
	x, y := scroll.orig_xy()
	width := scroll.width - if scroll.active_y { ui.scrollbar_size } else { 0 }
	height := scroll.height - if scroll.active_x { ui.scrollbar_size } else { 0 }
	if event.x < x || event.x >= x + width || event.y < y || event.y >= y + height {
		return
	}
	view.comments.target = ''
	row := (event.y - y + scroll.offset_y) / list.item_height
	comment := view.comments.model.list_comment(row) or { return }
	view.comments.target = comment.user_key
	if !view.comments.model.following() {
		view.comments.model.select_list_row(row) or { return }
		list.selection = row
	}
}

fn (mut view PlayerView) block_comment_user(_ &ui.Button) {
	key := view.comments.target
	if key == '' || view.comments.right_release {
		return
	}
	view.comments.model.set_user_blocked(key, true) or { return }
	view.comments.blocked[key] = true
	view.comments.target = ''
	view.comments.dirty = true
	view.comments.position_ms = -1
}

fn (mut view PlayerView) tick_comments(window &ui.Window, now_ns i64) danmaku.Frame {
	position_ms := now_ns / 1_000_000
	if view.comments.position_ms != position_ms {
		view.comments.frame = view.comments.model.seek(position_ms)
		view.comments.position_ms = position_ms
	}
	frame := view.comments.frame
	// Follow OFF leaves the toolkit selection and scroll offset to the user.
	if view.comments.model.following() {
		row := frame.list_cursor or { -1 }
		if row != view.comments.cursor || view.comments.recenter_follow {
			mut list := window.get_or_panic[ui.ListBox]('player-comments')
			if list.scrollview.dragging != 0 {
				return frame
			}
			view.comments.cursor = row
			list.selection = row
			scroll := list.scrollview
			top := if row < 0 { 0 } else { row * list.item_height }
			bottom := top + list.item_height
			viewport := scroll.height - if scroll.active_x { ui.scrollbar_size } else { 0 }
			if view.comments.recenter_follow || top < scroll.offset_y {
				view.set_comment_scroll(mut list, top)
			} else if row >= 0 && bottom > scroll.offset_y + viewport {
				view.set_comment_scroll(mut list, bottom - viewport)
			}
			view.comments.recenter_follow = false
		}
	}
	return frame
}

fn (view &PlayerView) show_comment_controls(window &ui.Window) {
	mut follow := window.get_or_panic[ui.Button]('comments-follow')
	follow.disabled = view.comments.model.list_count() == 0
	label := if view.comments.model.following() { '追従 ON' } else { '再生位置に追従' }
	if follow.text != label {
		// set_text remeasures the button to its text. Keep its layout allocation.
		width, height := follow.width, follow.height
		follow.set_text(label)
		follow.width = width
		follow.height = height
	}
	mut block := window.get_or_panic[ui.Button]('comments-block')
	block.disabled = view.comments.target == ''
	mut target := window.get_or_panic[ui.Label]('comments-target')
	text := if view.comments.target != '' {
		'選択した投稿者: ${view.comments.target}'
	} else if view.comments.model.list_count() > 0 {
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
