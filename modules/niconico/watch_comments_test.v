module niconico

import danmaku
import net.http
import x.json2

fn comment_test_feed() AuthorizedStream {
	return AuthorizedStream{
		comments: WatchCommentSource{
			server:     'https://public.nvcomment.nicovideo.jp'
			thread_key: 'synthetic-thread'
			params:     '{"targets":[{"id":"123","fork":"main"},{"id":"456","fork":"owner"}],"language":"en-us"}'
		}
	}
}

fn comment_reply(body string, status int) CommentBatch {
	client := WatchClient{
		fetch: fn [body, status] (config http.FetchConfig) !http.Response {
			assert config.header.get(.cookie) == none && config.header.get(.authorization) == none
			assert config.url == 'https://public.nvcomment.nicovideo.jp/v1/threads'
			assert config.method == .post && config.validate && !config.allow_redirect
			assert config.data.contains('synthetic-thread')
			assert config.data.contains('ja-jp') && !config.data.contains('en-us')
			assert config.data.contains('main') && config.data.contains('owner')
			if status == 0 { return error('synthetic-upstream-message') }
			return http.Response{ status_code: status, body: body }
		}
	}
	return client.comment_batch(comment_test_feed())
}

fn test_mixed_commands_and_row_errors_are_isolated_before_strict_local_decode() {
	batch := comment_reply(r'{"meta":{"status":200},"data":{"threads":[{"comments":[
		{"vposMs":900,"body":"合成A","commands":["184","ue","bad token","red"],"userId":"123"},
		{"vposMs":1,"body":"unsafe\rbody"},
		{"vposMs":2,"body":"unsafe\u202e"},
		{"vposMs":3,"body":"unsafe\u0001"},
		{"vposMs":5,"body":"合成B","commands":["異体","big"]}
	]},{"comments":[{"vposMs":5,"body":"合成C","commands":["shita"]}]}]}}', 200)
	assert batch.report.state == .partial
	assert batch.report.targets == 2 && batch.report.threads == 2
	rows := batch.timeline.copy_rows()
	assert rows.map(it.text) == ['合成B', '合成C', '合成A']
	assert rows[0].style.size == .big && rows[1].style.placement == .bottom
	assert rows[2].style.placement == .top && rows[2].style.rgb == 0xff0000
	assert rows[2].user_key == ''
	assert batch.timeline.len() == 3
}

fn test_empty_page_filtered_unavailable_and_rejected_are_distinct() {
	assert comment_reply('{"meta":{"status":200},"data":{"threads":[]}}', 200).report.state == .empty
	assert comment_reply('{"meta":{"status":200},"data":{"threads":[{"comments":[{"vposMs":1,"body":""}]}]}}', 200).report.state == .filtered
	for body in ['{', '{}', '{"meta":{"status":200},"data":{}}',
		'{"meta":{"status":200},"data":{"threads":[{}]}}',
		'{"meta":{"status":200},"data":{"threads":null}}',
		'{"meta":{"status":200},"data":{"threads":[{"comments":null}]}}',
		'{"meta":{"status":200},"data":{"threads":"unsupported"}}'] {
		assert comment_reply(body, 200).report.state == .invalid_page
	}
	for status in [403, 429, 503] {
		http_result := comment_reply('synthetic-upstream-message', status)
		assert http_result.report.state == .http_status && http_result.report.status == status
		assert http_result.timeline.len() == 0
		api_result := comment_reply('{"meta":{"status":${status}},"data":{}}', 200)
		assert api_result.report.state == .api_status && api_result.report.status == status
	}
	assert comment_reply('', 0).report.state == .transport
	assert comment_reply('x'.repeat(watch_response_limit + 1), 200).report.state == .response_limit
	client := WatchClient{
		fetch: fn (_ http.FetchConfig) !http.Response {
			assert false, 'invalid feed must not be contacted'
			return error('unexpected')
		}
	}
	assert client.comment_batch(AuthorizedStream{}).report.state == .missing_feed
	good := comment_test_feed().comments
	assert client.comment_batch(AuthorizedStream{ comments: WatchCommentSource{ ...good, server: 'https://example.invalid' } }).report.state == .invalid_host
	assert client.comment_batch(AuthorizedStream{ comments: WatchCommentSource{ ...good, params: '{' } }).report.state == .invalid_params
}

fn test_large_normalized_batch_keeps_complete_rows_within_old_limits() {
	for size in [1, 500] {
		row := OfficialComment{ body: 'x'.repeat(size), vpos_ms: 1 }
		total := if size == 1 { danmaku.max_comments + 1 } else { 4500 }
		page := CommentPage{ threads: [CommentThread{ comments: []OfficialComment{len: total, init: row} }] }
		batch := normalize_comments(page, 1)
		assert batch.report.state == .limited
		encoded := json2.encode(TimelineRow{ position_ms: 1, text: row.body, commands: [], user_key: '' })
		n := batch.timeline.len()
		assert n > 0 && n <= danmaku.max_comments && n < total
		assert (encoded.len + 1) * n + 1 <= danmaku.max_input_bytes
		assert n == danmaku.max_comments || (encoded.len + 1) * (n + 1) + 1 > danmaku.max_input_bytes
	}
}

fn test_command_limit_cannot_remove_anonymity_and_reveal_user_id() {
	mut tokens := []string{len: 16, init: 'red'}
	tokens << '184'
	input := OfficialComment{
		body:     '有効'
		commands: tokens
		user_id:  '123'
	}
	page := CommentPage{ threads: [CommentThread{ comments: [input] }] }
	batch := normalize_comments(page, 1)
	assert batch.report.state == .partial
	rows := batch.timeline.copy_rows()
	assert rows.len == 1 && rows[0].user_key == ''
	assert rows[0].style.rgb == 0xff0000
}
