module main

import app
import gg
import localvod
import niconico
import os
import playback
import ui

$if windows && amd64 && official_signin ? {
	import officiallogin
}

const ink = gg.rgb(23, 38, 62)
const muted = gg.rgb(76, 94, 121)
const border = gg.rgb(206, 218, 234)
const accent = gg.rgb(33, 82, 171)
const local_x264_tail_flag = '--x264-tail-compat'

@[heap]
struct Desktop {
	fixture bool
	client  niconico.Client
	watch_client niconico.WatchClient
	service_probe bool
	backend playback.Backend
	backend_factory playback.Factory
	portable bool
mut:
	session           app.Session
	search_lookup     Lookup
	total             i64
	player            PlayerController
	player_error      bool
	library           DesktopLibrary
	resource_heading  string
	search_total      i64
	search_status     app.LookupStatus
	watch_request     ?WatchRequest
	next_watch_ticket u64
	account niconico.AccountState
	account_cookie string
	account_job ?chan AccountResult
	watch_player &WatchPlayback = &WatchPlayback{}
}

fn main() {
	portable := '--portable' in os.args
	if portable {
		$if !(windows && amd64) {
			eprintln('--portable は Windows x64 に対応します。')
			exit(1)
		}
		if os.args[1..].any(it != '--portable' && !it.starts_with('--backend=')) {
			eprintln('--portable [--backend=media-foundation | --backend=pure-v]')
			exit(1)
		}
	}
	$if windows && amd64 && official_signin ? {
		if os.args.len in [2, 3] && os.args[1] == '--official-login' {
			parent := if os.args.len == 3 { os.args[2].int() } else { 0 }
			officiallogin.run(false, parent) or {
				eprintln(err.msg())
				exit(1)
			}
			return
		}
		$if official_signin_probe ? {
			if os.args.len == 3 && os.args[1] in ['--synthetic-profile-write', '--synthetic-profile-read'] {
				officiallogin.check_profile(os.args[1] == '--synthetic-profile-read') or {
					os.write_file(os.args[2], err.msg()) or {}
					exit(1)
				}
				os.write_file(os.args[2], 'OK') or { exit(1) }
				return
			}
			if os.args.len == 3 && os.args[1] == '--official-login-check' {
				officiallogin.run(true, 0) or {
					os.write_file(os.args[2], err.msg()) or {}
					exit(1)
				}
				os.write_file(os.args[2], 'WebView2 InPrivate controller, local page and profile removal passed') or {
					exit(1)
				}
				return
			}
		}
	}

	$if local_vod_ci ? {
		if os.args.len >= 2 && os.args[1] == '--local-split-vod-check' {
			compat := os.args.len == 5 && os.args[4] == local_x264_tail_flag
			if os.args.len != 4 && !compat {
				eprintln('--local-split-vod-check MASTER PCM [${local_x264_tail_flag}]')
				exit(1)
			}
			check_local_vod(os.args[2], os.args[3], compat) or {
				os.write_file(os.args[3] + '.error', err.msg()) or {}
				eprintln('local rejected: ${err.msg()}')
				exit(1)
			}
			return
		}
	}
	local_split := '--local-split-vod' in os.args
	x264_tail_compat := os.args.len == 3 && os.args[1] == '--local-split-vod'
		&& os.args[2] == local_x264_tail_flag
	if local_x264_tail_flag in os.args && !x264_tail_compat {
		eprintln('--local-split-vod [${local_x264_tail_flag}]')
		exit(1)
	}
	if local_split {
		if os.args.len != 2 && !x264_tail_compat {
			eprintln('--local-split-vod [${local_x264_tail_flag}]')
			exit(1)
		}
		if !localvod.supported() {
			eprintln('ローカル分離 HLS は Linux と Windows x64 に対応します。')
			exit(1)
		}
	}
	font_path := japanese_font() or {
		eprintln(err.msg())
		exit(1)
	}
	// The window and V UI widget styles load their default fonts separately.
	if os.setenv('VUI_FONT', font_path, true) != 0 {
		eprintln('日本語フォントを設定できません。')
		exit(1)
	}
	if os.args.len >= 2 && os.args[1] == '--local-video' {
		run_local_backend(font_path, os.args[2..])
		return
	}
	if local_split {
		run_split_vod_player(font_path, 0, false, true, x264_tail_compat)
		return
	}
	if '--split-vod-player' in os.args {
		seek_fixture := os.args.len == 4 && os.args[3] == '--seek-fixture'
		if (os.args.len != 3 && !seek_fixture) || os.args[1] != '--split-vod-player' {
			eprintln('--split-vod-player PORT [--seek-fixture]')
			exit(1)
		}
		port := stream_decimal(os.args[2], 65_535) or { 0 }
		if port == 0 {
			eprintln('ループバックのポートを数字で指定してください。')
			exit(1)
		}
		run_split_vod_player(font_path, port, seek_fixture, false, false)
		return
	}
	if '--loopback-player' in os.args {
		if os.args.len != 3 || os.args[1] != '--loopback-player' {
			eprintln('--loopback-player PORT')
			exit(1)
		}
		port := stream_decimal(os.args[2], 65_535) or { 0 }
		if port == 0 {
			eprintln('ループバックのポートを数字で指定してください。')
			exit(1)
		}
		run_player(font_path, port)
		return
	}
	if '--player' in os.args {
		run_player(font_path, 0)
		return
	}
	mut backend_flag := ''
	for arg in os.args[1..] {
		if arg.starts_with('--backend=') {
			if backend_flag != '' || arg == '--backend=' {
				eprintln('再生方式は一つ指定してください。')
				exit(1)
			}
			backend_flag = arg.all_after('--backend=')
		}
	}
	backend := playback.select_backend(backend_flag) or {
		eprintln(err.msg())
		exit(1)
	}
	fixture := '--fixture' in os.args
	mut client := if fixture || portable {
		niconico.new_client()
	} else {
		public_client() or {
			eprintln('匿名 HTTPS プロキシの設定を確認してください。')
			exit(1)
		}
	}
	mut watch_client := niconico.new_watch_client()
	mut service_probe := false
	$if watch_ui_probe ? {
		if os.args.len in [3, 4] && os.args[1] == '--watch-ui-fixture' {
			port := stream_decimal(os.args[2], 65_535) or { 0 }
			client, watch_client = niconico.watch_probe_clients(port) or {
				eprintln(err.msg())
				exit(1)
			}
			service_probe = true
		}
	}
	mut desktop := &Desktop{
		fixture: fixture
		client:  client
		watch_client: watch_client
		service_probe: service_probe
		backend: backend
		backend_factory: playback.NativeFactory{backend: backend}
		portable: portable
		library: load_desktop_library(fixture || service_probe, portable)
		session: if fixture { app.new_demo_session() } else { app.Session{} }
	}
	mut window := ui.window(
		title:            'Niconico Desktop V'
		width:            960
		height:           700
		min_width:        820
		min_height:       610
		font_path:        font_path
		bg_color:         gg.rgb(242, 246, 252)
		enable_dragndrop: false
		on_init:          desktop.init
		on_draw:          desktop.poll_lookups
		on_quit_request:  desktop.close_service_resources
		layout:           desktop.layout()
	)
	desktop.install_service_player(mut window)
	ui.run(window)
	desktop.poll_watch_start()
	desktop.player.close()
}

fn (desktop &Desktop) layout() &ui.Stack {
	return ui.column(
		margin_:  24
		spacing:  16
		widths:   ui.stretch
		heights:  [ui.compact, ui.compact, ui.compact, ui.compact, ui.stretch]
		children: [
			desktop.account_bar(),
			desktop.search_bar(),
			ui.row(
				spacing:  8
				widths:   [
					184.0,
					72.0,
					ui.compact,
					ui.compact,
					ui.stretch,
				]
				heights:  40.0
				children: [
					action('sort', '並び順 投稿日時', desktop.next_sort),
					action('direction', '降順', desktop.flip_direction),
					action('save-search', '検索条件を保存', desktop.save_search),
					action('saved-searches', '保存検索', desktop.show_saved_searches),
					ui.label(id: 'library-status', text_color: muted, justify: ui.center_left),
				]
			),
			ui.row(
				spacing:  8
				widths:   [
					ui.stretch,
					ui.compact,
					ui.compact,
				]
				heights:  40.0
				children: [
					ui.textbox(
						id:            'bookmark-url'
						height:        40
						fitted_height: true
						placeholder:   'マイリスト・投稿者・シリーズの公式 URL'
						text_size:     16
						bg_color:      gg.white
					),
					action('register', '登録', desktop.register_resource),
					action('bookmarks', '登録一覧', desktop.show_bookmarks),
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
							28.0,
							26.0,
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
							ui.label(
								id:         'last-viewed'
								text_size:  15
								text_color: muted
								justify:    ui.center_left
							),
							ui.row(
								spacing:  8
								widths:   [
									ui.stretch,
									ui.compact,
								]
								heights:  40.0
								children: [
									action('player', if desktop.fixture {
											'プレイヤーを開く'
										} else if service_player_supported() {
											'再生'
										} else {
											'配信再生はWindows x64対応'
										}, desktop.open_player),
									action('description-links', '概要欄のリンク',
										desktop.show_description_links),
								]
							),
						]
					),
				]
			),
		]
	)
}

fn (desktop &Desktop) search_bar() &ui.Stack {
	mut widths := [f64(ui.compact)]
	mut controls := []ui.Widget{}
	controls << action('search-tab', '動画一覧', desktop.show_search)
	$if windows && amd64 {
		controls << action('local-media', 'ローカル動画', desktop.open_local_video)
		widths << ui.compact
	}
	if desktop.fixture {
		controls << action('mylist-tab', '合成マイリスト', desktop.show_mylist)
		widths << ui.compact
	}
	widths << [f64(ui.stretch), ui.compact, ui.compact]
	controls << ui.textbox(
		id:            'query'
		height:        40
		fitted_height: true
		placeholder:   'キーワード・タグ・動画ID・公式動画URL'
		text_size:     16
		bg_color:      gg.white
		on_enter:      desktop.submit_query
	)
	controls << action('keyword', 'キーワード検索', desktop.search_keyword)
	controls << action('tag', 'タグ検索', desktop.search_tag)
	return ui.row(spacing: 8, widths: ui.Size(widths), heights: 40.0, children: controls)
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
	desktop.refresh_library_controls(window)
	desktop.refresh_results(window)
	desktop.start_account_job(window, .startup)
}

fn (mut desktop Desktop) show_search(button &ui.Button) {
	window := button.ui.window
	if desktop.session.collection == .resource {
		desktop.search_lookup.cancel()
		desktop.search_lookup.state.status = desktop.search_status
		desktop.total = desktop.search_total
		desktop.session.show(.search)
	} else if desktop.session.collection == .mylist {
		desktop.session.show(.search)
	}
	desktop.library.panel = .results
	desktop.player_error = false
	desktop.refresh_results(window)
	desktop.update_redraw(window)
}

fn (mut desktop Desktop) show_mylist(button &ui.Button) {
	if !desktop.fixture {
		return
	}
	desktop.session.show(.mylist)
	desktop.player_error = false
	desktop.library.panel = .results
	desktop.refresh_results(button.ui.window)
}

fn (mut desktop Desktop) search_keyword(button &ui.Button) {
	desktop.submit_search(button.ui.window, .keyword)
}

fn (mut desktop Desktop) search_tag(button &ui.Button) {
	desktop.run_search(button.ui.window, .tag)
}

fn (mut desktop Desktop) submit_query(mut query ui.TextBox) {
	desktop.submit_search(query.ui.window, desktop.session.mode)
}

fn (mut desktop Desktop) submit_search(window &ui.Window, mode app.SearchMode) {
	if mode == .keyword {
		input := desktop.search_key(window, mode).text
		if target := niconico.parse_resource(input) {
			if target.kind == .video {
				desktop.open_resource(window, target)
				return
			}
		}
	}
	desktop.run_search(window, mode)
}

fn (mut desktop Desktop) run_search(window &ui.Window, mode app.SearchMode) {
	key := desktop.search_key(window, mode)
	query := key.query() or {
		if key.text != '' {
			desktop.library.message = '検索語と並び順を確認してください'
			desktop.refresh_library_controls(window)
			return
		}
		niconico.SearchQuery{}
	}
	desktop.search_lookup.cancel()
	desktop.total = -1
	desktop.library.panel = .results
	desktop.library.message = ''
	if desktop.fixture {
		desktop.session.search(key.text, mode)
		if key.text != '' {
			videos := ordered_fixture_videos(desktop.session.visible_videos(),
				desktop.library.sort_index, key.direction)
			desktop.session.set_search_results(key.text, mode, videos)
		}
	} else {
		desktop.session.set_search_results(query.text, mode, [])
		if query.text != '' {
			desktop.search_lookup.start(desktop.client, LookupRequest{ kind: .search, query: query })
		}
	}
	desktop.player_error = false
	desktop.refresh_library_controls(window)
	desktop.refresh_results(window)
	desktop.update_redraw(window)
}

fn (mut desktop Desktop) poll_lookups(window &ui.Window) {
	desktop.refresh_watch_start(window)
	desktop.poll_account(window)
	desktop.poll_service_player(window)
	desktop.log_watch_probe_controls(window)
	search_status := desktop.search_lookup.state.status
	if result := desktop.search_lookup.poll(desktop.client) {
		if result.status in [.ready, .empty] {
			desktop.total = result.total
			if result.request.kind == .resource {
				desktop.session.set_resource_results(result.videos)
			} else {
				query := result.request.query
				mode := if query.mode == .exact_tag { app.SearchMode.tag } else { .keyword }
				desktop.session.set_search_results(query.text, mode, result.videos)
			}
			if desktop.library.panel == .links {
				desktop.library.panel = .results
			}
			desktop.refresh_results(window)
			if desktop.service_probe {
				desktop.watch_player.view.log('service-results ${result.videos.len}')
			}
		} else {
			desktop.refresh_search_status(window)
		}
	} else if search_status != desktop.search_lookup.state.status {
		desktop.refresh_search_status(window)
	}
	desktop.update_redraw(window)
}

fn (desktop &Desktop) update_redraw(window &ui.Window) {
	mut state := window.get_ui()
	mut graphics := state.gg
	needs_poll := desktop.search_lookup.state.status == .loading || desktop.watch_request != none
		|| desktop.account_job != none || desktop.watch_player.active()
	graphics.ui_mode = !needs_poll
}

fn (desktop &Desktop) refresh_results(window &ui.Window) {
	mut list := window.get_or_panic[ui.ListBox]('videos')
	videos := desktop.session.visible_videos()
	list.reset()
	list.hovering = -1
	list.selection = -1
	if desktop.library.panel == .results {
		selected := desktop.session.selected_video() or { app.Video{} }
		for i, video in videos {
			list.add_item(video.id, display_line(video.title, 72))
			if video.id == selected.id {
				list.selection = i
			}
		}
	} else {
		desktop.add_library_rows(mut list)
	}
	window.update_layout()
	desktop.refresh_search_status(window)
	desktop.refresh_details(window)
}

fn (desktop &Desktop) refresh_search_status(window &ui.Window) {
	mut heading := window.get_or_panic[ui.Label]('results-heading')
	count := desktop.session.visible_videos().len
	section := if desktop.session.collection == .resource {
		desktop.resource_heading
	} else if desktop.session.collection == .mylist {
		'合成マイリスト'
	} else if desktop.session.mode == .tag {
		'タグ検索'
	} else {
		'キーワード検索'
	}
	heading.set_text(match desktop.library.panel {
		.searches {
			'保存検索 ・ ${desktop.library.snapshot.searches.len}件'
		}
		.bookmarks {
			'登録一覧 ・ ${desktop.library.snapshot.bookmarks.len}件'
		}
		.links {
			'概要欄のリンク ・ ${desktop.library.links.len}件'
		}
		.results {
			if desktop.fixture {
				'${section} ・ ${count}件'
			} else {
				match desktop.search_lookup.state.status {
					.idle {
						'検索語を入力してください'
					}
					.ready {
						if desktop.total >= 0 {
							'${section} ・ ${count} / ${desktop.total}件'
						} else {
							'${section} ・ ${count}件'
						}
					}
					.empty {
						if desktop.session.collection == .resource {
							'スナップショットに該当動画なし'
						} else {
							'${section} ・ 0件'
						}
					}
					.unsupported {
						if desktop.session.collection == .resource {
							'公開APIでの取得は未対応'
						} else {
							'公開APIではこの並び順は未対応'
						}
					}
					else {
						lookup_message(desktop.search_lookup.state.status)
					}
				}
			}
		}
	})
	mut ui_state := window.get_ui()
	ui_state.refresh()
}

fn (mut desktop Desktop) select_video(list &ui.ListBox) {
	if desktop.library.panel != .results {
		desktop.open_library_row(list)
		return
	}
	id, _ := list.selected_item()
	previous := desktop.session.selected_video() or { app.Video{} }
	if desktop.session.select_video(id) {
		desktop.player_error = false
		if id != previous.id && desktop.player.is_open() {
			desktop.play_selection(false)
		}
		desktop.refresh_details(list.ui.window)
		desktop.update_redraw(list.ui.window)
	}
}

fn (mut desktop Desktop) open_player(button &ui.Button) {
	if !desktop.fixture && service_player_supported() {
		video := desktop.session.selected_video() or { return }
		desktop.start_service_stream(button.ui.window, video.id, none, false)
		return
	}
	desktop.play_selection(true)
	desktop.refresh_details(button.ui.window)
	desktop.refresh_library_controls(button.ui.window)
	desktop.update_redraw(button.ui.window)
}

fn (mut desktop Desktop) play_selection(explicit bool) {
	if !desktop.fixture { return }
	video := desktop.session.selected_video() or { return }
	desktop.poll_watch_start()
	desktop.player_error = false
	ticket := desktop.watch_ticket(video, explicit)
	desktop.player.open(video.id, display_line(video.title, 72), desktop.fixture, ticket) or {
		desktop.player_error = true
		return
	}
	desktop.request_watch_start(ticket, video)
}

fn (desktop &Desktop) refresh_details(window &ui.Window) {
	mut heading := window.get_or_panic[ui.Label]('detail-heading')
	mut title := window.get_or_panic[ui.Label]('video-title')
	mut description := window.get_or_panic[ui.Label]('video-description')
	mut tags := window.get_or_panic[ui.Label]('video-tags')
	mut player := window.get_or_panic[ui.Button]('player')
	mut links := window.get_or_panic[ui.Button]('description-links')
	mut watched := window.get_or_panic[ui.Label]('last-viewed')
	heading.set_text(if desktop.player_error {
		'プレイヤーを開けませんでした'
	} else {
		'動画詳細'
	})
	if video := desktop.session.selected_video() {
		title.set_text(display_line(video.title, 72))
		description.set_text(display_description(video.description))
		date := video.posted_at.all_before('T')
		metadata := if date != '' { '${date}  ・  ' } else { '' }
		tags.set_text(display_line(metadata + video.tags.join('  /  '), 85))
		watched.set_text(desktop.last_viewed_text(video))
		links.disabled = description_destinations(video.description).len == 0
		player.disabled = !desktop.fixture && !service_player_supported()
	} else {
		title.set_text(if desktop.fixture || desktop.search_lookup.state.status == .empty {
			'該当する動画がありません'
		} else if desktop.session.collection == .resource {
			'表示できる動画情報がありません'
		} else {
			'動画を検索して選択してください'
		})
		description.set_text('')
		tags.set_text('')
		watched.set_text('')
		links.disabled = true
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


fn run_local_backend(font string, args []string) {
	value := if args.len > 0 && args[0].starts_with('--backend=') {
		args[0].all_after('--backend=')
	} else {
		''
	}
	if args.len > 1 || (value == '' && args.len == 1 && args[0].starts_with('-')) {
		eprintln('--local-video [ABSOLUTE-MP4 | --backend=media-foundation | --backend=pure-v]')
		exit(1)
	}
	backend := playback.select_backend(value) or {
		eprintln(err.msg())
		exit(1)
	}
	factory := playback.NativeFactory{backend: backend}
	if backend == .pure_v {
		if args.len > 0 && value == '' {
			eprintln('pure-v は --local-video --backend=pure-v からローカル HLS を選択してください。')
			exit(1)
		}
		factory.accepts(.local_split_hls) or {
			eprintln(err.msg())
			exit(1)
		}
		run_split_vod_player(font, 0, false, true, false)
		return
	}
	$if windows && amd64 {
		path := if value == '' && args.len == 1 { args[0] } else { '' }
		run_foundation_player(font, path, factory)
	}
}

fn (mut desktop Desktop) open_local_video(button &ui.Button) {
	mut child := os.new_process(os.executable())
	child.set_args(['--local-video', if desktop.backend == .pure_v { '--backend=pure-v' } else { '--backend=media-foundation' }])
	child.run()
	if child.pid <= 0 {
		desktop.player_error = true
		desktop.refresh_details(button.ui.window)
		desktop.update_redraw(button.ui.window)
	}
	child.close()
}
