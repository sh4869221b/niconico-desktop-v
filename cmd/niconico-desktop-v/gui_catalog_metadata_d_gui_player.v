module main

import app
import gui
import time

fn gui_catalog_posted_label(raw string) string {
	if date := time.parse_rfc3339(raw) {
		offset := date.zone() or { return '投稿日時不明' }
		minutes := if offset.offset < 0 { -offset.offset / 60 } else { offset.offset / 60 }
		sign := if offset.offset < 0 { '-' } else { '+' }
		return '投稿日時 ${date.year:04}-${date.month:02}-${date.day:02} ${date.hour:02}:${date.minute:02} ${sign}${minutes / 60:02}:${minutes % 60:02}'
	}
	return '投稿日時不明'
}

fn gui_catalog_metric_label(video app.Video) string {
	mut metrics := []string{cap: 2}
	if views := video.views {
		if views >= 0 { metrics << '再生数 ${views}' }
	}
	if comments := video.comments {
		if comments >= 0 { metrics << 'コメント数 ${comments}' }
	}
	return metrics.join('　')
}

fn gui_catalog_metadata(video app.Video, key string, chars int) gui.View {
	tone := gui.Color{70, 88, 114, 255}
	mut labels := [
		gui_japanese(gui_catalog_posted_label(video.posted_at), 13, tone),
	]
	if video.publisher_label != '' {
		publisher := '投稿者 ' + video.publisher_label
		labels << gui.text(
			text:       display_line(publisher, chars)
			a11y_label: display_line(publisher, 160)
			text_style: gui.TextStyle{ family: 'Noto Sans CJK JP', size: 13, color: tone }
		)
	}
	metrics := gui_catalog_metric_label(video)
	if metrics != '' {
		labels << gui_japanese(metrics, 13, tone)
	}
	return gui.column(
		id:      'catalog-metadata-' + key
		sizing:  gui.fill_fit
		padding: gui.padding_none
		spacing: 1
		clip:    true
		content: labels
	)
}

fn gui_catalog_metadata_probe(key string, video app.Video, w &gui.Window, mut player WatchPlayback) {
	$if watch_ui_probe ? {
		layout := w.find_layout_by_id('catalog-metadata-' + key) or { return }
		if key.starts_with('card-') {
			viewport := w.find_layout_by_id('catalog-results') or { return }
			if layout.shape.y < viewport.shape.y || layout.shape.y + layout.shape.height > viewport.shape.y + viewport.shape.height {
				return
			}
		}
		mut fits := true
		for child in layout.children {
			fits = fits && child.shape.x + child.shape.width <= layout.shape.x + layout.shape.width + 1
		}
		width, _ := w.window_size()
		player.view.log('catalog-metadata ${key} ${int(width)} ${int(fits)}|${gui_catalog_posted_label(video.posted_at)}|${video.publisher_label}|${gui_catalog_metric_label(video)}')
	}
}
