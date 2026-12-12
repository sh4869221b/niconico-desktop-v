module niconico

import net.http
import net.urllib
import time
import x.json2

const watch_origin = 'https://www.nicovideo.jp'
const delivery_host = 'delivery.domand.nicovideo.jp'
const asset_host = 'asset.domand.nicovideo.jp'
const watch_response_limit = 8 * 1024 * 1024

pub enum StreamQuality {
	auto
	economy
	high
}

pub struct WatchError {
	Error
pub:
	reason AccountFailure
	status int
	message string
}

pub fn (e WatchError) msg() string {
	return e.message
}

pub struct WatchClient {
	fetch PublicFetcher = fetch_watch_response
}

pub fn new_watch_client() WatchClient {
	return WatchClient{}
}

struct WatchTrack {
	id string
	is_available bool @[json: 'isAvailable']
	quality_level int @[json: 'qualityLevel']
}

struct WatchDomand {
	videos []WatchTrack
	audios []WatchTrack
	access_right_key string @[json: 'accessRightKey']
}

struct WatchVideo {
	id string
	title string
}

struct WatchTracker {
	watch_track_id string @[json: 'watchTrackId']
}

struct WatchMedia {
	domand WatchDomand
}

struct WatchCommentSource {
	server string
	thread_key string @[json: 'threadKey']
	params string @[raw]
}

struct WatchCommentInfo {
	nv_comment WatchCommentSource @[json: 'nvComment']
}

struct WatchData {
	video WatchVideo
	client WatchTracker
	media WatchMedia
	comment WatchCommentInfo
}

struct AccessRights {
	content_url string @[json: 'contentUrl']
}

struct RequestedOutputs {
	outputs [][]string
}

pub struct AuthorizedStream {
	playlist string
	delivery_cookie string
	delivery_path string
	delivery_expires i64
	comments WatchCommentSource
pub:
	title string
}

fn available_tracks(tracks []WatchTrack) []WatchTrack {
	mut result := []WatchTrack{}
	mut seen := map[string]bool{}
	for track in tracks {
		if track.is_available && track.id.len > 0 && track.id.len <= 128 && track.id !in seen {
			if result.len >= 24 {
				return []
			}
			seen[track.id] = true
			result << track
		}
	}
	result.sort_with_compare(fn (a &WatchTrack, b &WatchTrack) int {
		return if a.quality_level < b.quality_level { -1 } else if a.quality_level > b.quality_level { 1 } else { 0 }
	})
	return result
}

fn stream_outputs(media WatchDomand, quality StreamQuality) [][]string {
	video := available_tracks(media.videos)
	audio := available_tracks(media.audios)
	if video.len == 0 || audio.len == 0 {
		return []
	}
	match quality {
		.economy { return [[video.first().id, audio.first().id]] }
		.high { return [[video.last().id, audio.last().id]] }
		.auto {}
	}
	mut result := [][]string{cap: video.len * audio.len}
	for v in video {
		for a in audio {
			result << [v.id, a.id]
		}
	}
	return result
}

fn watch_error(reason AccountFailure, status int, message string) WatchError {
	return WatchError{reason: reason, status: status, message: message}
}

fn watch_http_error(status int, confirmed_session bool) WatchError {
	if status == 401 && confirmed_session {
		return watch_error(.session_expired, status, 'ニコニコのログインが失効しました。再確認してください。')
	}
	if status == 403 {
		return watch_error(.forbidden, status, 'ニコニコが再生要求を拒否しました (HTTP 403)。')
	}
	return watch_error(.server, status, 'ニコニコの再生要求が完了しませんでした (HTTP ${status})。')
}

// Session cookies and access keys are used only on the API calls that build
// their URL from a fixed host and validated inputs. Redirects are disabled.
fn (c WatchClient) request(method http.Method, target string, body string, extra map[string]string,
	session string, signed_watch bool) !http.Response {
	mut header := http.Header{}
	header.add(.accept_encoding, 'identity')
	header.add(.accept, '*/*')
	header.add(.referer, watch_origin + '/')
	header.add_custom('Origin', watch_origin)!
	header.add_custom('X-Frontend-ID', '6')!
	header.add_custom('X-Frontend-Version', '0')!
	header.add_custom('X-Niconico-Language', 'ja-jp')!
	if session != '' {
		if !valid_cookie_value(session) {
			return watch_error(.transport, 0, 'ログイン情報の形式を確認できませんでした。')
		}
		header.add(.cookie, 'user_session=' + session)
	}
	for key, value in extra {
		if value.len > 4096 || value.contains_any('\r\n') {
			return watch_error(.server, 0, '再生要求の形式を確認できませんでした。')
		}
		header.add_custom(key, value)!
	}
	response := c.fetch(watch_request(method, target, header, body, watch_response_limit)) or {
		return watch_error(.transport, 0, 'ニコニコと通信できませんでした。')
	}
	if response.status_code < 200 || response.status_code >= 300 {
		return watch_http_error(response.status_code, signed_watch)
	}
	if response.body.len > watch_response_limit {
		return watch_error(.server, 0, '再生応答が大きすぎます。')
	}
	return response
}

fn watch_request(method http.Method, target string, header http.Header, body string, limit int) http.FetchConfig {
	return http.FetchConfig{
		method: method
		url: target
		data: body
		header: header
		user_agent: app_name
		validate: true
		allow_redirect: false
		max_retries: 1
		read_timeout: 8 * time.second
		write_timeout: 8 * time.second
		stop_receiving_limit: limit + header_limit
	}
}

fn fetch_watch_response(config http.FetchConfig) !http.Response {
	return fetch_bounded(config, int(config.stop_receiving_limit) - header_limit)
}

fn valid_cookie_value(value string) bool {
	if value.len == 0 || value.len > 4096 {
		return false
	}
	for ch in value {
		if ch < 0x21 || ch > 0x7e || ch in [u8(0x22), 0x2c, 0x3b, 0x5c] {
			return false
		}
	}
	return true
}

fn watch_envelope[T](body string, signed_watch bool) !T {
	envelope := json2.decode[Envelope](body) or {
		return watch_error(.server, 0, 'ニコニコの応答を読み取れませんでした。')
	}
	if envelope.meta.status < 200 || envelope.meta.status >= 300 {
		return watch_http_error(envelope.meta.status, signed_watch)
	}
	return json2.decode[T](envelope.data) or {
		return watch_error(.server, 0, 'ニコニコの応答の形式を確認できませんでした。')
	}
}

// account_status uses the same account endpoint as MyGo. A profile cookie is
// evidence of a session to verify, never evidence of a signed-in account.
pub fn (c WatchClient) account_status(session string) SessionStatus {
	if session == '' {
		return .signed_out
	}
	response := c.request(.get, 'https://${catalog_host}/v1/users/me', '', {}, session, true) or {
		return if err is WatchError && err.reason == .session_expired { .signed_out } else { .unavailable }
	}
	// A watch grant may return 201. The account endpoint instead requires an
	// exact 200 on both layers before the GUI can claim a verified session.
	if response.status_code != 200 {
		return .unavailable
	}
	account := decode_data[map[string]json2.Any](response.body) or {
		return if err is ServiceError && err.status == 401 { .signed_out } else { .unavailable }
	}
	return if account.len > 0 { .signed_in } else { .unavailable }
}

fn permitted_delivery(raw string) !urllib.URL {
	if raw.len > 12_000 || raw.contains_any('\r\n\t\\') {
		return error('配信アドレスの形式を確認できませんでした。')
	}
	url := urllib.parse(raw)!
	if url.scheme != 'https' || raw.all_after('://').all_before('/').contains('@')
		|| url.fragment != '' || url.opaque != '' || !url.path.starts_with('/')
		|| url.path.starts_with('//') || url.path.contains_any('\\\r\n\t') {
		return error('配信アドレスの形式を確認できませんでした。')
	}
	if url.host == delivery_host || (url.host == asset_host && (url.path.ends_with('.cmfa')
		|| url.path.ends_with('.cmfv'))) {
		return url
	}
	return error('配信アドレスの形式を確認できませんでした。')
}

fn cookie_path_matches(scope string, request_path string) bool {
	return scope == request_path || request_path.starts_with(scope)
		&& (scope.ends_with('/') || request_path[scope.len] == `/`)
}

fn delivery_grant(response http.Response, playlist urllib.URL) ?http.Cookie {
	mut found := ?http.Cookie(none)
	for cookie in response.cookies() {
		domain := cookie.domain.trim_left('.')
		if cookie.name != 'domand_bid' || !cookie.secure || !valid_cookie_value(cookie.value)
			|| domain !in [delivery_host, 'domand.nicovideo.jp', 'nicovideo.jp']
			|| !cookie.path.starts_with('/') || !cookie_path_matches(cookie.path, playlist.path)
			|| cookie.max_age < 0 || (cookie.max_age == 0 && cookie.expires.unix() > 0
			&& cookie.expires.unix() <= time.now().unix()) {
			continue
		}
		if found != none {
			return none
		}
		found = cookie
	}
	return found
}

// authorize requests exactly one provider-issued HLS grant for the available
// A/V pairs. It never tests unavailable qualities or retries with another identity.
pub fn (c WatchClient) authorize(id string, session string, quality StreamQuality) !AuthorizedStream {
	if !valid_video_id(id) {
		return watch_error(.server, 0, '動画IDを確認できませんでした。')
	}
	action := query_string({'actionTrackId': 'AAAAAAAAAA_${time.now().unix_milli()}'})
	variant := if session == '' { 'v3_guest' } else { 'v3' }
	watch := c.request(.get, '${watch_origin}/api/watch/${variant}/${id}?${action}', '',
		{}, session, session != '')!
	data := watch_envelope[WatchData](watch.body, session != '')!
	media := data.media.domand
	pairs := stream_outputs(media, quality)
	if data.video.id != id || pairs.len == 0 || media.access_right_key == ''
		|| data.client.watch_track_id.len == 0 || data.client.watch_track_id.len > 256 {
		return watch_error(.insufficient_entitlement, 0, 'この動画に利用可能なHLS配信はありません。')
	}
	tracking := query_string({'actionTrackId': data.client.watch_track_id})
	reply := c.request(.post, 'https://${catalog_host}/v1/watch/${id}/access-rights/hls?${tracking}',
		json2.encode(RequestedOutputs{outputs: pairs}), {
		'Content-Type':       'application/json'
		'X-Access-Right-Key': media.access_right_key
		'X-Request-With':     watch_origin
	}, session, false)!
	rights := watch_envelope[AccessRights](reply.body, false)!
	playlist := permitted_delivery(rights.content_url) or {
		return watch_error(.server, 0, 'ニコニコの配信先を確認できませんでした。')
	}
	if playlist.host != delivery_host {
		return watch_error(.server, 0, 'ニコニコの配信先を確認できませんでした。')
	}
	grant := delivery_grant(reply, playlist) or {
		return watch_error(.insufficient_entitlement, 0, 'ニコニコの配信許可を確認できませんでした。')
	}
	return AuthorizedStream{
		playlist: rights.content_url
		delivery_cookie: grant.value
		delivery_path: grant.path
		delivery_expires: if grant.max_age > 0 { time.now().unix() + grant.max_age } else { grant.expires.unix() }
		title: data.video.title
		comments: data.comment.nv_comment
	}
}
