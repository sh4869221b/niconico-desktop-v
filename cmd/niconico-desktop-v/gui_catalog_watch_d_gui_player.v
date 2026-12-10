module main

import niconico

fn (mut desktop Desktop) start_catalog_stream(video string, title string, resume ?ResumeStream,
	refresh bool) bool {
	mut player := desktop.watch_player
	was_open := player.active()
	if player.gui == unsafe { nil } || !player.gui.launch() {
		return false
	}
	// Hold the selected engine through a same-video quality change or refresh.
	if !was_open || player.video != video {
		player.active_preference = player.preference
	}
	player.reset_stream()
	if player.active_preference.ffmpeg && player.quality == .auto { player.quality = .economy }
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
	player.request_watch(desktop.watch_client, desktop.account_cookie)
	return true
}

fn (mut desktop Desktop) drop_catalog_stream() {
	mut player := desktop.watch_player
	if player.gui != unsafe { nil } {
		player.gui.stop()
		player.video = ''
		player.reset_stream()
	}
}

fn (mut desktop Desktop) poll_catalog_stream() bool {
	mut player := desktop.watch_player
	if !player.active() || player.gui == unsafe { nil } { return false }
	reports := player.gui.pump(mut player.view)
	if player.gui.process == unsafe { nil } {
		player.video = ''
		player.reset_stream()
		player.view.log('gui-child-closed ${player.gui.generation} ${player.gui.exit_code}')
		return true
	}
	for report in reports {
		if report.generation == player.gui.generation && player.video != '' && player.job == none {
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
			timeline := <-job {
				player.comments_job = none
				player.gui.send(GuiWatchCommand{ kind: 'comments', comments: gui_watch_comment_batch(timeline) })
				player.view.log('service-comments ${timeline.len()}')
			}
			else {
			}
		}
	}
	if player.view.relay != unsafe { nil }
		&& player.view.relay.failure() == .stream_url_expired && !player.refreshed {
		desktop.start_catalog_stream(player.video, player.stream_title, player.position(), true)
	}
	return false
}

fn (mut desktop Desktop) open_catalog_source(source niconico.AuthorizedStream) {
	mut player := desktop.watch_player
	player.view.relay = catalog_playback_relay(desktop.watch_client, source, player.active_preference.ffmpeg) or {
		player.gui.send(GuiWatchCommand{ kind: 'failure', message: '配信のローカル中継を開始できませんでした。' })
		return
	}
	player.stream_title = source.title
	player.gui.send(GuiWatchCommand{
		kind:   'open'
		title:  display_line(source.title, 40)
		relay:  player.view.relay.url
		resume: player.resume
		ffmpeg: player.active_preference.ffmpeg
		ffmpeg_path: if player.active_preference.ffmpeg { player.active_preference.ffmpeg_path } else { '' }
		ffmpeg_gpu_adapter: player.active_preference.ffmpeg_gpu_adapter
	})
	player.resume = none
	player.view.log('service-open ${player.quality}')
	player.queue_watch_comments(desktop.watch_client, source)
}

fn catalog_playback_relay(client niconico.WatchClient, source niconico.AuthorizedStream, ffmpeg bool) !&niconico.StreamRelay {
	if ffmpeg { return client.ffmpeg_relay(source) }
	return client.relay(source)
}
