module main

import gui
import os
import sokol.sapp
import time

const gui_hd_fixture_video = 'sm987650001'

fn gui_hd_catalog_requested(desktop &Desktop) bool {
	$if windows && amd64 && watch_ui_probe && mf_ui_probe ? {
		return desktop.service_probe && os.getenv('NICO_GUI_HD_AUTOPLAY') == '1'
			&& os.is_abs_path(os.getenv('NICONICO_FIXTURE_LIBRARY_DIR'))
	}
	return false
}

fn gui_hd_catalog_tick(mut catalog GuiCatalog, mut window gui.Window) {
	mut desktop := catalog.desktop
	mut player := desktop.watch_player
	now := time.sys_mono_now()
	if catalog.hd_fixture_deadline == 0 {
		catalog.hd_fixture_deadline = now + u64(55 * time.second)
		if !player.preference.ffmpeg || desktop.account_cookie != ''
			|| !desktop.start_catalog_stream(gui_hd_fixture_video, 'Synthetic HD', none, false) {
			player.view.log('hd-catalog refused')
			sapp.quit()
		} else {
			player.view.log('hd-catalog started')
			mut context := window.context()
			context.ui_mode = false
		}
		return
	}
	if desktop.poll_catalog_stream() && player.gui.process == unsafe { nil } {
		player.view.log('hd-catalog closed ${player.gui.exit_code}')
		sapp.quit()
	} else if now >= catalog.hd_fixture_deadline {
		desktop.drop_catalog_stream()
		player.view.log('hd-catalog timeout')
		sapp.quit()
	}
}

fn gui_hd_child_finished(mut view GuiFoundation) bool {
	if view.watch == unsafe { nil } || view.watch.video != gui_hd_fixture_video
		|| os.getenv('NICO_GUI_HD_AUTOPLAY') != '1'
		|| !os.is_abs_path(os.getenv('NICONICO_FIXTURE_LIBRARY_DIR')) {
		return false
	}
	if view.hd_fixture_closed {
		return true
	}
	if view.player.failure == '' && !view.status.ended {
		return false
	}
	view.hd_fixture_closed = true
	if view.status.ended && view.watch.ffmpeg && view.status.audio && view.player.failure == '' {
		view.player.log('hd-child eos')
	} else {
		view.player.log('hd-child failed')
	}
	view.player.clear()
	sapp.quit()
	return true
}
