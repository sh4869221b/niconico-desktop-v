module main

import app
import gg
import os
import ui

const ink = gg.rgb(23, 38, 62)
const muted = gg.rgb(76, 94, 121)
const border = gg.rgb(206, 218, 234)
const accent = gg.rgb(33, 82, 171)

@[heap]
struct Desktop {
mut:
	session app.Session
}

fn main() {
	font_path := japanese_font() or {
		eprintln(err.msg())
		exit(1)
	}
	// The window and V UI widget styles load their default fonts separately.
	if os.setenv('VUI_FONT', font_path, true) != 0 {
		eprintln('日本語フォントを設定できません。')
		exit(1)
	}
	desktop := &Desktop{
		session: app.new_demo_session()
	}
	window := ui.window(
		title:            'Niconico Desktop V'
		width:            960
		height:           564
		min_width:        820
		min_height:       470
		font_path:        font_path
		bg_color:         gg.rgb(242, 246, 252)
		enable_dragndrop: false
		on_init:          desktop.refresh_library
		layout:           desktop.layout()
	)
	ui.run(window)
}

fn (desktop &Desktop) layout() &ui.Stack {
	return ui.column(
		margin_:  24
		spacing:  16
		widths:   ui.stretch
		heights:  [ui.compact, ui.compact, ui.stretch]
		children: [
			ui.row(
				widths:   [ui.stretch, ui.compact]
				heights:  48.0
				children: [
					ui.label(
						text:       'Niconico Desktop V'
						text_size:  31
						text_color: ink
						justify:    ui.center_left
					),
					ui.label(
						text:       'デモ • ニコニコ未接続'
						text_size:  15
						text_color: muted
						justify:    ui.center_right
					),
				]
			),
			ui.row(
				spacing:  8
				widths:   [
					ui.compact,
					ui.compact,
					ui.stretch,
					ui.compact,
					ui.compact,
				]
				heights:  40.0
				children: [
					action('search-tab', '動画一覧', desktop.show_search),
					action('mylist-tab', 'マイリスト', desktop.show_mylist),
					ui.textbox(
						id:            'query'
						height:        40
						fitted_height: true
						placeholder:   'キーワードやタグを入力'
						text_size:     16
						bg_color:      gg.white
						on_enter:      desktop.submit_query
					),
					action('keyword', 'キーワード検索', desktop.search_keyword),
					action('tag', 'タグ検索', desktop.search_tag),
				]
			),
			ui.row(
				spacing:  16
				widths:   [
					0.4,
					ui.stretch,
				]
				heights:  ui.stretch
				children: [
					ui.column(
						margin_:   16
						spacing:   8
						bg_color:  gg.white
						bg_radius: 10
						widths:    ui.stretch
						heights:   [30.0, ui.stretch]
						children:  [
							ui.label(
								id:         'results-heading'
								text_size:  18
								text_color: ink
								justify:    ui.center_left
							),
							ui.listbox(
								id:               'videos'
								item_height:      43
								scrollview:       false
								text_size:        17
								text_color:       ink
								border_color:     border
								bg_color:         gg.white
								bg_color_pressed: gg.rgb(218, 232, 255)
								bg_color_hover:   gg.rgb(236, 243, 255)
								on_change:        desktop.select_video
							),
						]
					),
					ui.column(
						margin_:   16
						spacing:   8
						bg_color:  gg.white
						bg_radius: 10
						widths:    ui.stretch
						heights:   [
							30.0,
							ui.stretch,
							44.0,
							38.0,
							40.0,
						]
						children:  [
							ui.label(
								id:         'detail-heading'
								text_size:  18
								text_color: ink
								justify:    ui.center_left
							),
							ui.column(
								bg_color:  gg.rgb(24, 41, 67)
								bg_radius: 8
								margin_:   18
								widths:    ui.stretch
								heights:   ui.stretch
								children:  [
									ui.label(
										id:         'video-title'
										clipping:   true
										text_size:  23
										text_color: gg.white
										justify:    ui.center_left
									),
								]
							),
							ui.label(
								id:         'video-description'
								clipping:   true
								text_size:  15
								text_color: ink
								justify:    ui.center_left
							),
							ui.label(
								id:         'video-tags'
								clipping:   true
								text_size:  15
								text_color: muted
								justify:    ui.center_left
							),
							action('player', 'プレイヤーを開く', desktop.toggle_player),
						]
					),
				]
			),
		]
	)
}

fn action(id string, label string, callback ui.ButtonFn) &ui.Button {
	primary := id in ['keyword', 'player']
	return ui.button(
		id:               id
		text:             label
		on_click:         callback
		height:           40
		text_size:        15
		radius:           6
		border_color:     if primary { accent } else { border }
		bg_color:         if primary { accent } else { gg.white }
		bg_color_pressed: if primary { gg.rgb(25, 59, 128) } else { gg.rgb(220, 233, 253) }
		bg_color_hover:   if primary { gg.rgb(44, 102, 202) } else { gg.rgb(236, 243, 255) }
		text_color:       if primary { gg.white } else { ink }
	)
}

fn (mut desktop Desktop) show_search(button &ui.Button) {
	desktop.session.show(.search)
	desktop.refresh_library(button.ui.window)
}

fn (mut desktop Desktop) show_mylist(button &ui.Button) {
	desktop.session.show(.mylist)
	desktop.refresh_library(button.ui.window)
}

fn (mut desktop Desktop) search_keyword(button &ui.Button) {
	desktop.run_search(button.ui.window, .keyword)
}

fn (mut desktop Desktop) search_tag(button &ui.Button) {
	desktop.run_search(button.ui.window, .tag)
}

fn (mut desktop Desktop) submit_query(mut query ui.TextBox) {
	desktop.run_search(query.ui.window, desktop.session.mode)
}

fn (mut desktop Desktop) run_search(window &ui.Window, mode app.SearchMode) {
	query := window.get_or_panic[ui.TextBox]('query')
	desktop.session.search(query.get_text(), mode)
	desktop.refresh_library(window)
}

fn (mut desktop Desktop) refresh_library(window &ui.Window) {
	mut list := window.get_or_panic[ui.ListBox]('videos')
	mut heading := window.get_or_panic[ui.Label]('results-heading')
	videos := desktop.session.visible_videos()
	section := if desktop.session.collection == .mylist {
		'マイリスト'
	} else if desktop.session.query == '' && desktop.session.mode == .keyword {
		'動画一覧'
	} else if desktop.session.mode == .tag {
		'タグ検索結果'
	} else {
		'キーワード検索結果'
	}
	heading.set_text('${section} ・ ${videos.len}件')
	list.reset()
	list.hovering = -1
	for video in videos {
		list.add_item(video.id, video.title)
	}
	list.selection = if videos.len > 0 { 0 } else { -1 }
	desktop.refresh_details(window)
}

fn (mut desktop Desktop) select_video(list &ui.ListBox) {
	id, _ := list.selected_item()
	if desktop.session.select_video(id) {
		desktop.refresh_details(list.ui.window)
	}
}

fn (mut desktop Desktop) toggle_player(button &ui.Button) {
	if desktop.session.player_open() {
		desktop.session.close_player()
	} else if !desktop.session.open_player() {
		return
	}
	desktop.refresh_details(button.ui.window)
}

fn (desktop &Desktop) refresh_details(window &ui.Window) {
	mut heading := window.get_or_panic[ui.Label]('detail-heading')
	mut title := window.get_or_panic[ui.Label]('video-title')
	mut description := window.get_or_panic[ui.Label]('video-description')
	mut tags := window.get_or_panic[ui.Label]('video-tags')
	mut player := window.get_or_panic[ui.Button]('player')
	player_open := desktop.session.player_open()
	heading.set_text(if player_open { 'プレイヤー' } else { '動画詳細' })
	if video := desktop.session.selected_video() {
		title.set_text(video.title)
		description.set_text(if player_open {
			'デモモードでは再生できません。'
		} else {
			video.description
		})
		tags.set_text(video.tags.join('  /  '))
		player.disabled = false
	} else {
		title.set_text('該当する動画がありません')
		description.set_text('')
		tags.set_text('')
		player.disabled = true
	}
	player.set_text(if player_open {
		'プレイヤーを閉じる'
	} else {
		'プレイヤーを開く'
	})
	mut ui_state := window.get_ui()
	ui_state.refresh()
}

fn japanese_font() !string {
	override := os.getenv('NICONICO_UI_FONT')
	path := if override != '' {
		override
	} else {
		os.join_path(os.dir(os.executable()), 'NotoSansCJKjp-Regular.otf')
	}
	if os.is_file(path) && os.is_readable(path) && os.file_ext(path).to_lower() in ['.otf', '.ttf'] {
		return os.abs_path(path)
	}
	return error('実行ファイルの隣に NotoSansCJKjp-Regular.otf を置くか、NICONICO_UI_FONT に日本語 OTF/TTF ファイルを指定してください。')
}
