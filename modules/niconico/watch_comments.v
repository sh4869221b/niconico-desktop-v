module niconico

import danmaku
import net.urllib
import x.json2

struct CommentPage {
	threads []CommentThread
}

struct CommentThread {
	comments []OfficialComment
}

struct OfficialComment {
	body string
	vpos_ms i64 @[json: 'vposMs']
	commands []string
	user_id string @[raw; json: 'userId']
}

struct TimelineRow {
	position_ms i64
	text string
	commands []string
	user_key string
}

// No account cookie is attached to the comment host. The provider's thread
// key is sent only to the authorized comment endpoint and never to the UI.
pub fn (c WatchClient) stream_comments(source AuthorizedStream) !danmaku.Timeline {
	feed := source.comments
	origin := urllib.parse(feed.server) or { return error('コメント配信の情報がありません。') }
	if origin.scheme != 'https' || feed.server.all_after('://').contains('@') || origin.raw_query != ''
		|| origin.fragment != '' || origin.path !in ['', '/'] || origin.host !in [
		'public.nvcomment.nicovideo.jp',
		'nvcomment.nicovideo.jp',
		'nv-comment.nicovideo.jp',
	] || feed.thread_key == '' || feed.thread_key.len > 4096 {
		return error('コメント配信の情報がありません。')
	}
	mut params := json2.decode[map[string]json2.Any](feed.params) or {
		return error('コメント配信の情報がありません。')
	}
	params['language'] = json2.Any('ja-jp')
	reply := c.request(.post, 'https://${origin.host}/v1/threads',
		json2.encode({
			'params':      json2.Any(params)
			'threadKey':   json2.Any(feed.thread_key)
			'additionals': json2.Any(map[string]json2.Any{})
		}), {
		'Content-Type':      'text/plain;charset=UTF-8'
		'X-Client-Os-Type': 'others'
	}, '', false)!
	page := watch_envelope[CommentPage](reply.body, false)!
	mut output := []TimelineRow{}
	for lane in page.threads {
		for row in lane.comments {
			if output.len >= danmaku.max_comments {
				break
			}
			if row.body.len == 0 || row.body.len > 512 || row.body.count('\n') > 7
				|| row.vpos_ms < 0 || row.vpos_ms > danmaku.max_position_ms {
				continue
			}
			user := if row.user_id.starts_with('"') {
				json2.decode[string](row.user_id) or { '' }
			} else if row.user_id.bytes().all(it >= `0` && it <= `9`) {
				row.user_id
			} else {
				''
			}
			finite := row.commands.filter(it.len > 0 && it.len <= 24)
			output << TimelineRow{
				position_ms: row.vpos_ms
				text: row.body
				commands: finite[..if finite.len > 16 { 16 } else { finite.len }]
				user_key: comment_user_key(user, row.commands)
			}
		}
	}
	return danmaku.decode_comments(json2.encode(output))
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
