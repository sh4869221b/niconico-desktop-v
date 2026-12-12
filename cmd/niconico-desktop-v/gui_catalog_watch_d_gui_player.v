module main

import librarymodel
import niconico
import time

fn (mut desktop Desktop) start_catalog_stream(video string, title string, resume ?ResumeStream,
	refresh bool) bool {
	mut player := desktop.watch_player
	was_open := player.active()
	if player.gui == unsafe { nil } { return false }
	if !player.gui.launch() {
		player.gui.retry_video = video
		return false
	}
	player.reset_stream()
	if !was_open { player.view.log('gui-child ${player.gui.process.pid}') }
	player.video = video
	player.stream_title = title
	player.resume = resume
	player.refreshed = refresh
	player.view.notice = if refresh {
		'配信許可を更新しています'
	} else {
		'視聴許可を確認しています'
	}
	player.gui.begin(video, display_line(title, 40), '${player.quality}', player.view.notice)
	player.view.factory.accepts(.authorized_relay) or {
		player.gui.send(GuiWatchCommand{ kind: 'failure', message: err.msg() })
		return true
	}
	// An account check clears unverified session data. An empty value after
	// that check is only a guest decision when the result was signed_out.
	// Guest-only builds never start an account generation.
	if desktop.account.generation != 0 && desktop.account.status == .unavailable {
		message := if desktop.account_job != none {
			'ログイン確認中です。確認後にもう一度再生してください。'
		} else {
			'ログイン状態を確認できません。設定からログイン状態を再確認してください。'
		}
		player.gui.send(GuiWatchCommand{ kind: 'failure', message: message })
		return true
	}
	player.request_watch(desktop.watch_client, if visitor_build() { '' } else { desktop.account_cookie })
	return true
}

fn (mut desktop Desktop) drop_catalog_stream() {
	mut player := desktop.watch_player
	if player.gui != unsafe { nil } {
		player.gui.stop()
		player.gui.retry_video = ''
		player.history_pending = false
		player.video = ''
		player.reset_stream()
	}
}

fn (mut desktop Desktop) poll_catalog_stream() bool {
	mut player := desktop.watch_player
	if !player.active() || player.gui == unsafe { nil } { return false }
	reports := player.gui.pump(mut player.view)
	mut changed := false
	for report in reports {
		if report.generation != player.gui.generation { continue }
		if report.kind == 'playing' {
			changed = desktop.record_catalog_visit() || changed
		} else if report.kind == 'unavailable' {
			// Only an explicit playback failure offers a retry. Closing the
			// window, including during preparation, carries no such meaning.
			player.gui.retry_video = player.video
			changed = true
		}
	}
	if player.gui.process == unsafe { nil } {
		player.history_pending = false
		player.video = ''
		player.reset_stream()
		player.view.log('gui-child-closed ${player.gui.generation} ${player.gui.exit_code}')
		return true
	}
	for report in reports {
		if report.kind == 'quality' && report.generation == player.gui.generation && player.video != '' && player.job == none {
			player.advance_quality()
			desktop.start_catalog_stream(player.video, player.stream_title, report.resume, false)
		}
	}

	if job := player.job {
		select {
			result := <-job {
				player.job = none
				if source := result.source {
					desktop.open_catalog_source(source)
				} else {
					player.gui.send(GuiWatchCommand{ kind: 'failure', message: result.message })
					if niconico.account_action(.initial_playback, result.failure, desktop.account.status) ==
						.clear_and_offer_signin {
						desktop.account.invalidate()
						desktop.account.status = .signed_out
						desktop.account_cookie = ''
						// The child may display the error. Its old relay was closed before requesting a grant.
						return true
					}
				}
			}
			else {
			}
		}
	}
	if job := player.comments_job {
		select {
			batch := <-job {
				player.comments_job = none
				player.gui.send(GuiWatchCommand{
					kind: 'comments'
					comment_report: batch.report
					comments: gui_watch_comment_batch(batch.timeline)
				})
				player.view.log('service-comments ${batch.timeline.len()}')
			}
			else {
			}
		}
	}
	if player.view.relay != unsafe { nil }
		&& player.view.relay.failure() == .stream_url_expired && !player.refreshed {
		desktop.start_catalog_stream(player.video, player.stream_title, player.position(), true)
	}
	return changed
}

fn (mut desktop Desktop) record_catalog_visit() bool {
	mut player := desktop.watch_player
	if visitor_build() || !player.history_pending || player.video == '' { return false }
	// A new user launch creates one visit. Quality and grant renewals keep the same visit.
	player.history_pending = false
	store := desktop.library.store or { return false }
	desktop.library.snapshot = store.record_visit(librarymodel.VideoVisit{
		video_id: player.video
		name: player.stream_title
		watched_at_ms: time.now().unix_milli()
	}) or {
		desktop.library.message = '視聴履歴を保存できませんでした'
		return true
	}
	player.view.log('catalog-history-recorded ${player.gui.generation}')
	return true
}

fn (mut desktop Desktop) open_catalog_source(source niconico.AuthorizedStream) {
	mut player := desktop.watch_player
	player.view.relay = desktop.watch_client.relay(source) or {
		player.gui.send(GuiWatchCommand{ kind: 'failure', message: '配信のローカル中継を開始できませんでした。' })
		return
	}
	player.stream_title = source.title
	player.gui.send(GuiWatchCommand{
		kind:   'open'
		title:  display_line(source.title, 40)
		relay:  player.view.relay.url
		resume: player.resume
	})
	player.resume = none
	player.view.log('service-open ${player.quality}')
	player.queue_watch_comments(desktop.watch_client, source)
}
