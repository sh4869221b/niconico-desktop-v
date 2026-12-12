module main

import gui
import playback

const normal_speed_index = 2
const playback_speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
const speed_labels = ['0.5×', '0.75×', '1×', '1.25×', '1.5×', '1.75×', '2×']

fn gui_speed_select(view &GuiFoundation, window &gui.Window) gui.View {
	return window.select(
		id: 'mf-rate'
		id_focus: 215
		a11y_label: '再生速度'
		min_width: 102
		max_width: 102
		text_style: gui.TextStyle{ family: 'Noto Sans CJK JP', size: 16 }
		select: [speed_labels[view.speed_index]]
		options: speed_labels
		on_select: fn (selection []string, mut _ gui.Event, mut w gui.Window) {
			if selection.len != 1 { return }
			index := speed_labels.index(selection[0])
			if index < 0 { return }
			mut state := w.state[GuiFoundation]()
			if mut session := state.player.session {
				if state.status.ready && !state.restore_speed {
					gui_change_speed(mut state, mut session, index)
				}
			}
		}
	)
}

fn gui_change_speed(mut view GuiFoundation, mut session playback.Session, index int) {
	actual := session.set_rate(playback_speeds[index]) or {
		view.speed_notice = ' • 速度変更不可（${speed_labels[view.speed_index]}）'
		view.player.log('mf-rate-rejected ${index}')
		return
	}
	accepted := playback_speeds.index(actual)
	if accepted >= 0 {
		view.speed_index = accepted
	}
	view.speed_notice = if accepted == index { '' } else { ' • 再生速度 ${actual}×' }
	view.player.log('mf-rate ${index} ${actual:.2f}')
}
