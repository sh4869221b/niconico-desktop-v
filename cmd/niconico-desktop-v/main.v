module main

import app
import gg
import niconico
import os
import ui

const ink = gg.rgb(23, 38, 62)
const muted = gg.rgb(76, 94, 121)
const border = gg.rgb(206, 218, 234)
const accent = gg.rgb(33, 82, 171)

@[heap]
struct Desktop {
	fixture bool
	client  niconico.Client
mut:
	session       app.Session
	search_lookup Lookup
	detail_lookup Lookup
	detail        ?app.Video
	total         i64
	player        PlayerController
	player_error  bool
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
	if '--player' in os.args {
		run_player(font_path)
		return
	}
	fixture := '--fixture' in os.args
	client := if fixture {
		niconico.new_client()
	} else {
		public_client() or {
			eprintln('匿名 HTTPS プロキシの設定を確認してください。')
			exit(1)
		}
	}
	mut desktop := &Desktop{
		fixture: fixture
		client:  client
		session: if fixture { app.new_demo_session() } else { app.Session{} }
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
		on_init:          desktop.init
		on_draw:          desktop.poll_lookups
		layout:           desktop.layout()
	)
	ui.run(window)
	desktop.player.close()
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
						text:       if desktop.fixture {
							'合成フィクスチャ • ログイン未接続'
						} else {
							'公開検索 • ログイン未接続'
						}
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
								scrollview:       true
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
							72.0,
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
							action('player', 'プレイヤーを開く', desktop.open_player),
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

fn public_client() !niconico.Client {
	mut proxy := os.getenv('https_proxy')
	if proxy == '' {
		proxy = os.getenv('HTTPS_PROXY')
	}
	if proxy != '' {
		return niconico.new_proxy_client(proxy, os.getenv('SSL_CERT_FILE'))
	}
	return niconico.new_client()
}

fn (mut desktop Desktop) init(window &ui.Window) {
	mut mylist := window.get_or_panic[ui.Button]('mylist-tab')
	mylist.disabled = !desktop.fixture
	desktop.refresh_library(window)
}

fn (mut desktop Desktop) show_search(button &ui.Button) {
	if desktop.session.collection == .mylist {
		desktop.session.show(.search)
		desktop.refresh_library(button.ui.window)
	}
}

fn (mut desktop Desktop) show_mylist(button &ui.Button) {
	if desktop.fixture {
		desktop.session.show(.mylist)
		desktop.refresh_library(button.ui.window)
	}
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
	query := window.get_or_panic[ui.TextBox]('query').get_text().trim(' \t\r\n　')
	if desktop.fixture {
		desktop.session.search(query, mode)
	} else {
		desktop.detail_lookup.cancel()
		desktop.detail = none
		desktop.session.set_search_results(query, mode, [])
		if query == '' {
			desktop.search_lookup.cancel()
		} else {
			desktop.search_lookup.start(desktop.client, LookupRequest{
				kind:  .search
				query: query
				mode:  mode
			})
		}
	}
	desktop.player_error = false
	desktop.refresh_library(window)
	desktop.update_redraw(window)
}

fn (mut desktop Desktop) poll_lookups(window &ui.Window) {
	search_status := desktop.search_lookup.state.status
	if result := desktop.search_lookup.poll(desktop.client) {
		if result.status in [.ready, .empty] {
			desktop.total = result.total
			desktop.session.set_search_results(result.request.query, result.request.mode,
				result.videos)
			desktop.begin_detail()
			desktop.refresh_library(window)
		} else {
			desktop.refresh_search_status(window)
		}
	} else if search_status != desktop.search_lookup.state.status {
		desktop.refresh_search_status(window)
	}
	detail_status := desktop.detail_lookup.state.status
	if result := desktop.detail_lookup.poll(desktop.client) {
		if result.status == .ready {
			desktop.detail = result.detail
		}
		desktop.refresh_details(window)
	} else if detail_status != desktop.detail_lookup.state.status {
		desktop.refresh_details(window)
	}
	desktop.update_redraw(window)
}

fn (desktop &Desktop) update_redraw(window &ui.Window) {
	mut state := window.get_ui()
	mut graphics := state.gg
	needs_poll := desktop.search_lookup.state.status == .loading
		|| desktop.detail_lookup.state.status == .loading
	graphics.ui_mode = !needs_poll
}

fn (desktop &Desktop) refresh_library(window &ui.Window) {
	mut list := window.get_or_panic[ui.ListBox]('videos')
	videos := desktop.session.visible_videos()
	list.reset()
	list.hovering = -1
	for video in videos {
		list.add_item(video.id, display_line(video.title, 72))
	}
	list.selection = if videos.len > 0 { 0 } else { -1 }
	window.update_layout()
	desktop.refresh_search_status(window)
	desktop.refresh_details(window)
}

fn (desktop &Desktop) refresh_search_status(window &ui.Window) {
	mut heading := window.get_or_panic[ui.Label]('results-heading')
	count := desktop.session.visible_videos().len
	section := if desktop.session.collection == .mylist {
		'マイリスト'
	} else if desktop.session.mode == .tag {
		'タグ検索'
	} else {
		'キーワード検索'
	}
	heading.set_text(if desktop.fixture {
		'${section} ・ ${count}件'
	} else {
		match desktop.search_lookup.state.status {
			.idle { '検索語を入力してください' }
			.ready { '${section} ・ ${count} / ${desktop.total}件' }
			.empty { '${section} ・ 0件' }
			else { lookup_message(desktop.search_lookup.state.status) }
		}
	})
	mut ui_state := window.get_ui()
	ui_state.refresh()
}

fn (mut desktop Desktop) begin_detail() {
	desktop.detail_lookup.cancel()
	desktop.detail = none
	if !desktop.fixture {
		if video := desktop.session.selected_video() {
			desktop.detail_lookup.start(desktop.client, LookupRequest{ kind: .detail, id: video.id })
		}
	}
}

fn (mut desktop Desktop) select_video(list &ui.ListBox) {
	id, _ := list.selected_item()
	previous := desktop.session.selected_video() or { app.Video{} }
	if desktop.session.select_video(id)
		&& (id != previous.id || desktop.detail_lookup.state.status !in [.ready, .loading]) {
		desktop.player_error = false
		desktop.begin_detail()
		if id != previous.id && desktop.player.is_open() {
			desktop.play_selection()
		}
		desktop.refresh_details(list.ui.window)
		desktop.update_redraw(list.ui.window)
	}
}

fn (mut desktop Desktop) open_player(button &ui.Button) {
	desktop.play_selection()
	desktop.refresh_details(button.ui.window)
}

fn (mut desktop Desktop) play_selection() {
	video := desktop.session.selected_video() or { return }
	desktop.player_error = false
	desktop.player.open(video.id, display_line(video.title, 72), desktop.fixture) or {
		desktop.player_error = true
	}
}

fn (desktop &Desktop) refresh_details(window &ui.Window) {
	mut heading := window.get_or_panic[ui.Label]('detail-heading')
	mut title := window.get_or_panic[ui.Label]('video-title')
	mut description := window.get_or_panic[ui.Label]('video-description')
	mut tags := window.get_or_panic[ui.Label]('video-tags')
	mut player := window.get_or_panic[ui.Button]('player')
	status := desktop.detail_lookup.state.status
	heading.set_text(if desktop.player_error {
		'プレイヤーを開けませんでした'
	} else if !desktop.fixture && status !in [.idle, .ready] {
		'詳細 ・ ' + lookup_message(status)
	} else {
		'動画詳細'
	})
	if selected := desktop.session.selected_video() {
		video := desktop.detail or { selected }
		title.set_text(display_line(video.title, 72))
		description.set_text(display_description(video.description))
		date := video.posted_at.all_before('T')
		metadata := if date != '' { '${date}  ・  ' } else { '' }
		tags.set_text(display_line(metadata + video.tags.join('  /  '), 85))
		player.disabled = false
	} else {
		title.set_text(if desktop.fixture || desktop.search_lookup.state.status == .empty {
			'該当する動画がありません'
		} else {
			'動画を検索して選択してください'
		})
		description.set_text('')
		tags.set_text('')
		player.disabled = true
	}
	mut ui_state := window.get_ui()
	ui_state.refresh()
}

fn lookup_message(status app.LookupStatus) string {
	return match status {
		.loading { '取得中…' }
		.timeout { '取得がタイムアウトしました' }
		.network_error { '通信に失敗しました' }
		.unavailable { '公開情報を取得できません' }
		.access_denied { 'アクセスが拒否されました' }
		.rate_limited { '利用制限中です' }
		else { 'データを取得できませんでした' }
	}
}

fn display_line(raw string, max_chars int) string {
	mut chars := []rune{cap: max_chars}
	for letter in raw.runes() {
		if chars.len == max_chars {
			return chars.string() + '…'
		}
		chars << if letter < 32 || letter == 127 { rune(` `) } else { letter }
	}
	return chars.string()
}

fn display_description(raw string) string {
	chars := display_line(raw, 96).runes()
	mut lines := []string{}
	for start := 0; start < chars.len; start += 32 {
		end := if start + 32 < chars.len { start + 32 } else { chars.len }
		lines << chars[start..end].string()
	}
	return lines.join('\n')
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
