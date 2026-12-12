module main

import niconico

// Only fixed labels and counts/status codes belong in the UI. The number of
// targets in the request is independent of the returned thread count.
fn comment_heading(report niconico.CommentReport, normal string) string {
	code := 'C${int(report.state):02}'
	match report.state {
		.ready { return normal }
		.empty, .filtered {
			label := if report.state == .empty { '0件' } else { '対象外' }
			targets := if report.targets < 0 { '-' } else { report.targets.str() }
			return 'コメント ${label} ${code} ${targets}/${report.threads}'
		}
		.partial { return 'コメント 一部除外 ${code}' }
		.limited { return 'コメント 上限到達 ${code}' }
		.http_status, .api_status { return 'コメント取得失敗 ${code}/${report.status}' }
		else { return 'コメント取得失敗 ${code}' }
	}
}
