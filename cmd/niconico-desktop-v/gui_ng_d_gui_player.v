module main

import danmaku
import gui
import librarymodel
import math

struct GuiCommentNG {
mut:
	store     ?librarymodel.Store
	rules     []string
	visible   bool
	selection int = -1
	notice    string
	probe     string
	items     []gui.ListBoxOption
}

fn gui_load_rules(fixture bool) GuiCommentNG {
	if visitor_build() { return GuiCommentNG{} }
	failed := GuiCommentNG{ notice: 'NG設定を読み込めません' }
	path := library_directory(fixture, false) or { return failed }
	store := librarymodel.open_store(path) or { return failed }
	rules := store.comment_rules() or { return failed }
	return GuiCommentNG{ store: store, rules: rules }
}

fn gui_ng_scope(view &GuiFoundation) string {
	if view.watch == unsafe { nil } { return 'sm1' }
	return view.watch.video
}

// Map saved digests to this batch only. Never transfer these IDs to a log.
fn gui_filter_comments(mut view GuiFoundation) {
	mut comments := &view.player.comments
	mut blocked := map[string]bool{}
	if view.ng.rules.len > 0 {
		mut saved := map[string]bool{}
		for rule in view.ng.rules { saved[rule] = true }
		mut seen := map[string]bool{}
		for row in comments.model.timeline_snapshot().copy_rows() {
			if row.user_key == '' || row.user_key in seen { continue }
			seen[row.user_key] = true
			rule := librarymodel.comment_rule(gui_ng_scope(view), row.user_key) or { continue }
			if rule in saved { blocked[row.user_key] = true }
		}
	}
	comments.model.replace_blocked(blocked) or {
		view.ng.notice = 'NG設定を適用できません'
		return
	}
	comments.frame = comments.model.frame()
	comments.target = ''
	view.comment_rows = []gui.ListBoxOption{}
}

fn gui_edit_rule(mut view GuiFoundation, rule string, block bool) {
	mut ng := &view.ng
	if store := ng.store {
		ng.rules = store.change_comment_rule(rule, block) or {
			ng.notice = 'NG設定を保存できません'
			return
		}
	} else if visitor_build() || view.watch == unsafe { nil } {
		if block && rule !in ng.rules {
			if visitor_build() && ng.rules.len >= danmaku.max_blocked_users {
				ng.notice = 'NG登録数の上限です'
				return
			}
			ng.rules << rule
		} else if !block {
			ng.rules = ng.rules.filter(it != rule)
		}
	} else {
		ng.notice = 'NG設定を利用できません'
		return
	}
	gui_filter_comments(mut view)
	ng.items = []gui.ListBoxOption{}
	ng.selection = -1
	ng.notice = if block { 'NG登録済み' } else { 'NG解除済み' }
	view.player.log('mf-ng-change ${int(block)} ${ng.rules.len} ${view.player.comments.model.list_count()}')
}

fn gui_block_comment(mut view GuiFoundation, mut w gui.Window) {
	mut comments := &view.player.comments
	cursor := comments.frame.list_cursor or { -1 }
	if cursor < 0 || comments.target == '' || comments.model.following() {
		view.ng.notice = '投稿者のある行を選択してください'
		return
	}
	key := comments.target
	rule := librarymodel.comment_rule(gui_ng_scope(view), key) or { return }
	mut next := 0
	for i in 0 .. cursor {
		row := comments.model.list_comment(i) or { continue }
		if row.user_key != key { next++ }
	}
	gui_edit_rule(mut view, rule, true)
	if rule !in view.ng.rules { return }
	count := comments.model.list_count()
	if count > 0 {
		next = math.min(next, count - 1)
		gui_choose_comment(mut view, next)
		view.ng.notice = 'NG登録済み　' + view.ng.notice
		if count > 1 { view.comment_scroll_target = f32(next) / (count - 1) }
		w.set_id_focus(gui_comment_focus)
	}
}

fn gui_ng_manager(mut view GuiFoundation, width f32, height f32, mut w gui.Window) gui.View {
	if view.ng.items.len != view.ng.rules.len {
		view.ng.items = []gui.ListBoxOption{cap: view.ng.rules.len}
		for i, rule in view.ng.rules {
			scope := rule.all_before('/')
			label := if visitor_build() {
				'この再生のみ'
			} else if scope == '*' {
				'全動画'
			} else if view.watch == unsafe { nil } {
				'この再生のみ'
			} else {
				scope
			}
			view.ng.items << gui.list_box_option(i.str(), label + '  #' + rule[rule.len - 8..], i.str())
		}
	}
	items := view.ng.items
	index := view.ng.selection
	return gui.column(
		id:      'mf-comment-panel'
		width:   width
		height:  height
		sizing:  gui.fixed_fixed
		padding: gui.padding_none
		content: [
			gui_japanese(if items.len == 0 {
				'NG登録はありません'
			} else {
				'NGユーザー（${items.len}件）'
			},
				18, gui.theme().text_style.color),
			gui_mf_button('ng-back', 217, 124, '一覧に戻る', fn (_ &gui.Layout, mut _ gui.Event, mut win gui.Window) {
				mut state := win.state[GuiFoundation]()
				state.ng.visible = false
				win.set_id_focus(gui_comment_focus)
				if state.player.comments.model.following() { gui_follow_comment(mut state) }
			}),
			// Give the focus to a non-scrolling wrapper. The list box consumes
			// navigation keys for scrolling before the window receives them.
			gui.column(
				id_focus: 218
				sizing:   gui.fill_fill
				padding:  gui.padding_none
				content:  [
					w.list_box(
						id:           'ng-list'
						a11y_label:   'NGユーザーの選択'
						id_scroll:    218
						data:         items
						sizing:       gui.fill_fill
						height:       height - 115
						selected_ids: if index < 0 { []string{} } else { [index.str()] }
						text_style:   gui.TextStyle{ family: 'Noto Sans CJK JP', size: 14 }
						on_select:    fn (ids []string, mut _ gui.Event, mut win gui.Window) {
							if ids.len == 0 { return }
							mut state := win.state[GuiFoundation]()
							state.ng.selection = ids[0].int()
							win.set_id_focus(218)
						}
					),
				]
			),
			gui_mf_button('ng-remove', 219, 174, '選択したNGを解除', fn (_ &gui.Layout, mut _ gui.Event, mut win gui.Window) {
				mut state := win.state[GuiFoundation]()
				if state.ng.selection < 0 || state.ng.selection >= state.ng.rules.len {
					state.ng.notice = '解除する行を選択してください'
					return
				}
				rule := state.ng.rules[state.ng.selection]
				gui_edit_rule(mut state, rule, false)
			}),
		]
	)
}

$if mf_ui_probe ? {
	fn gui_probe_ng(mut view GuiFoundation, window &gui.Window) {
		mut controls := []string{}
		ids := if view.ng.visible {
			['ng-back', 'mf-comment-panel', 'ng-remove']
		} else {
			['ng-manage', 'mf-comment-panel', 'comments-block']
		}
		for id in ids {
			layout := window.find_layout_by_id(id) or { return }
			s := layout.shape
			controls << int(s.x + s.width / 2).str()
			controls << int(s.y + if id == 'mf-comment-panel' { f32(107) } else { s.height / 2 }).str()
		}
		state := '${int(view.ng.visible)} ${view.ng.rules.len} ${view.ng.selection} ${view.player.comments.model.list_count()} ' + controls.join(' ')
		if view.ng.probe != state {
			view.ng.probe = state
			view.player.log('mf-ng ${state}')
		}
	}
}
