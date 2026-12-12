module niconico

import danmaku
import net.urllib
import x.json2
import strings

struct CommentPage {
	threads []CommentThread @[required]
}

struct CommentThread {
	comments []OfficialComment @[required]
}

struct OfficialComment {
	body     string
	vpos_ms  i64 @[json: 'vposMs']
	commands []string
	user_id  string @[raw; json: 'userId']
}

struct TimelineRow {
	position_ms i64
	text        string
	commands    []string
	user_key    string
}

// These stable categories describe only the stage reached by the comment
// request. They never carry response bodies, server names, user IDs or keys.
pub enum CommentState {
	ready
	empty
	filtered
	partial
	limited
	missing_feed = 11
	invalid_host
	invalid_params
	transport    = 21
	http_status
	api_status
	invalid_page = 31
	timeline_error
	response_limit
}

pub struct CommentReport {
pub:
	state   CommentState
	status  int
	targets int
	threads int
}

pub struct CommentBatch {
pub:
	report   CommentReport
	timeline danmaku.Timeline
}

fn (report CommentReport) failed(state CommentState, status int) CommentBatch {
	return CommentBatch{
		report: CommentReport{ ...report, state: state, status: if status in 100 .. 600 {
			status
		} else {
			0
		} }
	}
}

pub fn (c WatchClient) stream_comments(source AuthorizedStream) !danmaku.Timeline {
	batch := c.comment_batch(source)
	if batch.report.state !in [.ready, .empty, .partial, .filtered, .limited] {
		return error('コメント取得失敗 C${int(batch.report.state)}')
	}
	return batch.timeline
}

// No account cookie is attached to the comment host. The provider's thread
// key is sent only to the authorized comment endpoint and never to the UI.
pub fn (c WatchClient) comment_batch(source AuthorizedStream) CommentBatch {
	feed := source.comments
	mut report := CommentReport{}
	if feed.server == '' || feed.thread_key == '' || feed.thread_key.len > 4096 {
		return report.failed(.missing_feed, 0)
	}
	origin := urllib.parse(feed.server) or { return report.failed(.invalid_host, 0) }
	if origin.scheme != 'https' || feed.server.all_after('://').contains('@') || origin.raw_query != ''
		|| origin.fragment != '' || origin.path !in ['', '/'] || origin.host !in [
		'public.nvcomment.nicovideo.jp',
		'nvcomment.nicovideo.jp',
		'nv-comment.nicovideo.jp',
	] {
		return report.failed(.invalid_host, 0)
	}
	mut params := json2.decode[map[string]json2.Any](feed.params) or {
		return report.failed(.invalid_params, 0)
	}
	// Count only the known shape for diagnostics. Forward any other provider
	// shape exactly as before, without manufacturing targets or fallback calls.
	mut count := -1
	if targets := params['targets'] {
		if targets is []json2.Any { count = targets.len }
	}
	report = CommentReport{ targets: count }
	params['language'] = json2.Any('ja-jp')
	reply := c.request(.post, 'https://${origin.host}/v1/threads',
		json2.encode({
			'params':      json2.Any(params)
			'threadKey':   json2.Any(feed.thread_key)
			'additionals': json2.Any(map[string]json2.Any{})
		}), {
			'Content-Type':     'text/plain;charset=UTF-8'
			'X-Client-Os-Type': 'others'
		}, '', false) or {
		if err is WatchError {
			if err.status > 0 { return report.failed(.http_status, err.status) }
			if err.reason == .server { return report.failed(.response_limit, 0) }
		}
		return report.failed(.transport, 0)
	}
	envelope := json2.decode[Envelope](reply.body) or { return report.failed(.invalid_page, 0) }
	if envelope.meta.status !in 200 .. 300 {
		return report.failed(if envelope.meta.status in 100 .. 600 {
			CommentState.api_status
		} else {
			CommentState.invalid_page
		}, envelope.meta.status)
	}
	page := json2.decode[CommentPage](envelope.data) or { return report.failed(.invalid_page, 0) }
	return normalize_comments(page, report.targets)
}

fn normalize_comments(page CommentPage, targets int) CommentBatch {
	report := CommentReport{ targets: targets, threads: page.threads.len }
	mut output := strings.new_builder(4096)
	output.write_u8(`[`)
	mut count := 0
	mut skipped := false
	mut limited := false
	for lane in page.threads {
		for row in lane.comments {
			if count >= danmaku.max_comments {
				limited = true
				break
			}
			if row.vpos_ms < 0 || row.vpos_ms > danmaku.max_position_ms
				|| !danmaku.displayable_text(row.body) {
				skipped = true
				continue
			}
			user := if row.user_id.starts_with('"') {
				json2.decode[string](row.user_id) or { '' }
			} else if row.user_id.bytes().all(it >= `0` && it <= `9`) {
				row.user_id
			} else {
				''
			}
			mut tokens := []string{cap: 16}
			for token in row.commands {
				if tokens.len == 16 {
					skipped = true
					break
				}
				if danmaku.displayable_token(token) {
					tokens << token
				} else {
					skipped = true
				}
			}
			// Resolve anonymity against the original tokens, even when some
			// style instructions were unusable or beyond the display limit.
			entry := json2.encode(TimelineRow{
				position_ms: row.vpos_ms
				text:        row.body
				commands:    tokens
				user_key:    comment_user_key(user, row.commands)
			})
			// Reserve the closing bracket. Never split a row or grow the
			// normalized representation beyond the existing input budget.
			if output.len + int(count > 0) + entry.len + 1 > danmaku.max_input_bytes {
				limited = true
				break
			}
			if count > 0 { output.write_u8(`,`) }
			output.write_string(entry)
			count++
		}
		if limited { break }
	}
	output.write_u8(`]`)
	timeline := danmaku.decode_comments(output.str()) or { return report.failed(.timeline_error, 0) }
	state := if limited {
		CommentState.limited
	} else if count == 0 {
		if skipped { CommentState.filtered } else { CommentState.empty }
	} else if skipped {
		CommentState.partial
	} else {
		CommentState.ready
	}
	return CommentBatch{ report: CommentReport{ ...report, state: state }, timeline: timeline }
}

pub fn is_public_comment_id(user string) bool {
	return user.len > 0 && user.len <= 20 && user[0] != `0` && user.bytes().all(it.is_digit())
}

fn comment_user_key(user string, commands []string) string {
	// Do not make unknown placeholders into shared block targets. Keep the
	// comment itself even if the provider supplies no supported author key.
	if user.starts_with('nvc:') || '184' in commands {
		opaque := user.trim_string_left('nvc:')
		if opaque.len == 27 && opaque.bytes().all(it.is_alnum() || it in [`_`, `-`]) {
			return user
		}
		return ''
	}
	return if is_public_comment_id(user) { user } else { '' }
}
