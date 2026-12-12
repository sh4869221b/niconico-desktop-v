module main

import niconico
import ui

$if windows && amd64 && official_signin ? {
	import officiallogin
}

enum AccountJobKind {
	startup
	recheck
	preflight_sign_in
	sign_in
	settings
}

struct AccountResult {
	ticket u64
	kind AccountJobKind
	status niconico.SessionStatus
	cookie string
	window_failed bool
}

fn (desktop &Desktop) account_bar() &ui.Stack {
	mut widths := [f64(ui.stretch), ui.compact]
	mut controls := []ui.Widget{}
	controls << ui.label(text: 'Niconico Desktop V', text_size: 31, text_color: ink,
		justify: ui.center_left)
	controls << ui.label(id: 'login-status', text: if desktop.fixture { '合成フィクスチャ' } else { '匿名検索' },
		text_size: 15, text_color: muted, justify: ui.center_right)
	$if windows && amd64 && official_signin ? {
		if !desktop.fixture {
			widths << [f64(ui.compact), ui.compact, ui.compact]
			controls << action('official-login', '公式ログイン', desktop.open_official_login)
			controls << action('official-account', 'アカウント', desktop.open_official_account)
			controls << action('account-recheck', '再確認', desktop.recheck_account)
		}
	}
	return ui.row(widths: widths, heights: 48.0, spacing: 8, children: controls)
}

fn (mut desktop Desktop) open_official_login(button &ui.Button) {
	desktop.start_account_job(button.ui.window, .preflight_sign_in)
}

fn (mut desktop Desktop) open_official_account(button &ui.Button) {
	desktop.start_account_job(button.ui.window, .settings)
}

fn (mut desktop Desktop) recheck_account(button &ui.Button) {
	desktop.start_account_job(button.ui.window, .recheck)
}

fn (mut desktop Desktop) start_account_job(window &ui.Window, kind AccountJobKind) {
	$if windows && amd64 && official_signin ? {
		if desktop.fixture || desktop.service_probe || desktop.account_job != none {
			return
		}
		visiting_site := kind in [.sign_in, .settings]
		if visiting_site {
			desktop.drop_service_player(window)
			desktop.account_cookie = ''
		}
		desktop.request_account(kind)
		mut status := window.get_or_panic[ui.Label]('login-status')
		status.set_text(if visiting_site { '公式アカウント画面' } else { 'ログイン確認中…' })
		desktop.update_redraw(window)
	}
}

fn (mut desktop Desktop) request_account(kind AccountJobKind) {
	$if windows && amd64 && official_signin ? {
		previous := desktop.account.status
		ticket := desktop.account.invalidate()
		if kind !in [.sign_in, .settings] {
			desktop.account.status = previous
		}
		job := chan AccountResult{cap: 1}
		desktop.account_job = job
		spawn account_job(desktop.watch_client, ticket, kind, desktop.portable, job)
	}
}

fn (mut desktop Desktop) take_account_result() ?AccountResult {
	if job := desktop.account_job {
		select {
			result := <-job {
				desktop.account_job = none
				if desktop.account.apply(result.ticket, result.status) {
					return result
				}
			}
			else {}
		}
	}
	return none
}

fn account_job(client niconico.WatchClient, ticket u64, kind AccountJobKind, portable bool, job chan AccountResult) {
	$if windows && amd64 && official_signin ? {
		mut failed := false
		if kind in [.sign_in, .settings] {
			officiallogin.account_window(kind == .settings, portable) or { failed = true }
		}
		cookie := officiallogin.session_cookie(portable) or {
			job <- AccountResult{ticket: ticket, kind: kind, window_failed: failed}
			return
		}
		verify_account(client, ticket, kind, cookie, failed, job)
	}
}

fn verify_account(client niconico.WatchClient, ticket u64, kind AccountJobKind, cookie string,
	failed bool, job chan AccountResult) {
	status := client.account_status(cookie)
	job <- AccountResult{
		ticket: ticket
		kind: kind
		status: status
		cookie: if status == .signed_in { cookie } else { '' }
		window_failed: failed
	}
}

fn (mut desktop Desktop) poll_account(window &ui.Window) {
	if result := desktop.take_account_result() {
		// A new login also supersedes earlier guest playback.
		// An indeterminate result never retains the old cookie.
		if desktop.account_cookie != result.cookie {
			desktop.drop_service_player(window)
		}
		desktop.account_cookie = result.cookie
		desktop.show_account_state(window, result.window_failed)
		if result.kind == .preflight_sign_in && result.status != .signed_in {
			desktop.start_account_job(window, .sign_in)
		}
	}
}

fn (mut desktop Desktop) expire_account(window &ui.Window) {
	desktop.account.invalidate()
	desktop.account.status = .signed_out
	desktop.account_cookie = ''
	mut player := desktop.watch_player
	if player.active() {
		message := player.view.failure
		player.video = ''
		player.reset(window)
		player.view.failure = message
		player.view.comments.blocked = map[string]bool{}
		player.view.label = ''
		mut title := window.get_or_panic[ui.Label]('service-title')
		title.set_text('')
	}
	desktop.show_account_state(window, false)
}

fn (desktop &Desktop) show_account_state(window &ui.Window, window_failed bool) {
	mut status := window.get_or_panic[ui.Label]('login-status')
	status.set_text(account_status_text(desktop.account.status, window_failed))
}

fn account_status_text(status niconico.SessionStatus, window_failed bool) string {
	if window_failed { return '公式画面を開けませんでした' }
	return match status {
		.signed_in { 'ログイン済み' }
		.signed_out { '未ログイン' }
		.unavailable { 'ログイン状態を確認できません' }
	}
}
