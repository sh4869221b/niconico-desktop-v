module niconico

import x.json2

pub enum SearchMode {
	keyword
	exact_tag
}

pub enum SearchSort {
	posted_at
	views
	last_comment_at
	likes
	comments
	mylists
	duration
	popular
	recommended
}

pub enum SortDirection {
	descending
	ascending
}

pub struct SearchQuery {
pub:
	text      string
	mode      SearchMode
	sort      SearchSort
	direction SortDirection
	offset    int
	limit     int = 32
}

pub enum SearchSource {
	snapshot
	public_catalog
}

pub struct SearchPage {
pub:
	videos      []Video
	total       i64
	next_offset ?int
	source      SearchSource
}

const snapshot_path = '/api/v2/snapshot/video/contents/search'
const snapshot_fields = 'contentId,title,description,thumbnailUrl,startTime,lastCommentTime,tags,lengthSeconds,viewCounter,commentCounter,likeCounter,mylistCounter,userId,channelId'

fn validated_search_text(input SearchQuery) !string {
	query := input.text.trim_space()
	if query.len == 0 || query.len > 1024 || input.limit < 1 || input.limit > 100
		|| input.offset < 0 || input.offset > 100_000 {
		return ServiceError{ kind: .invalid_input }
	}
	for b in query {
		if b < 32 || b == 127 {
			return ServiceError{ kind: .invalid_input }
		}
	}
	return query
}

fn snapshot_query(input SearchQuery) !map[string]string {
	query := validated_search_text(input)!
	if input.mode == .exact_tag && query.contains('"') {
		return ServiceError{ kind: .invalid_input }
	}
	sort_field := match input.sort {
		.posted_at { 'startTime' }
		.views { 'viewCounter' }
		.last_comment_at { 'lastCommentTime' }
		.likes { 'likeCounter' }
		.comments { 'commentCounter' }
		.mylists { 'mylistCounter' }
		.duration { 'lengthSeconds' }
		.popular, .recommended { return ServiceError{ kind: .unsupported_sort } }
	}
	direction := if input.direction == .ascending { '+' } else { '-' }
	return {
		'q':        if input.mode == .exact_tag { '"${query}"' } else { query }
		'targets':  if input.mode == .exact_tag { 'tagsExact' } else { 'title,description,tags' }
		'fields':   snapshot_fields
		'_sort':    direction + sort_field
		'_offset':  input.offset.str()
		'_limit':   input.limit.str()
		'_context': app_name
	}
}

struct SnapshotMeta {
	status      int
	total_count ?i64 @[json: 'totalCount']
}

struct SnapshotData {
	meta SnapshotMeta
	data ?[]SnapshotVideo
}

struct SnapshotVideo {
	id              string @[json: 'contentId']
	title           string
	description     string
	thumbnail       ?string @[json: 'thumbnailUrl']
	posted          ?string @[json: 'startTime']
	last_comment_at ?string @[json: 'lastCommentTime']
	tags            ?string
	duration        ?i64 @[json: 'lengthSeconds']
	views           ?i64 @[json: 'viewCounter']
	comments        ?i64 @[json: 'commentCounter']
	likes           ?i64 @[json: 'likeCounter']
	mylists         ?i64 @[json: 'mylistCounter']
	user_id         ?i64 @[json: 'userId']
	channel_id      ?i64 @[json: 'channelId']
}

fn tag_names(names []string) []string {
	mut seen := map[string]bool{}
	mut tags := []string{cap: names.len}
	for raw in names {
		name := raw.trim_space()
		if name != '' && name !in seen {
			seen[name] = true
			tags << name
		}
	}
	return tags
}

fn publisher_info(kind PublisherKind, id string, name string) ?Publisher {
	canonical := if kind == .channel { id.trim_string_left('ch') } else { id }
	if !valid_numeric_id(canonical) {
		return none
	}
	return Publisher{ kind: kind, id: canonical, name: name.trim_space() }
}

fn snapshot_publisher(row SnapshotVideo) ?Publisher {
	if id := row.channel_id {
		if channel := publisher_info(.channel, id.str(), '') {
			return channel
		}
	}
	if id := row.user_id {
		return publisher_info(.user, id.str(), '')
	}
	return none
}

fn snapshot_field_state(value ?string) SnapshotFieldState {
	text := value or { return .unavailable }
	return if text == '' { .empty } else { .present }
}

fn (row SnapshotVideo) video() Video {
	tags := if packed := row.tags { ?[]string(tag_names(packed.split(' '))) } else { none }
	thumbnail := thumbnail_url(row.thumbnail or { '' })
	mut thumbnail_state := snapshot_field_state(row.thumbnail)
	if thumbnail_state == .present && thumbnail == '' {
		thumbnail_state = .rejected
	}
	return Video{
		id:               row.id
		title:            row.title
		description:      row.description
		thumbnail_url:    thumbnail
		posted_at:        row.posted or { '' }
		last_comment_at:  row.last_comment_at or { '' }
		duration_seconds: row.duration
		views:            row.views
		comments:         row.comments
		likes:            row.likes
		mylists:          row.mylists
		tags:             tags
		publisher:        snapshot_publisher(row)
		snapshot_fields:  SnapshotFieldStates{
			posted_at:       snapshot_field_state(row.posted)
			last_comment_at: snapshot_field_state(row.last_comment_at)
			thumbnail_url:   thumbnail_state
		}
	}
}

fn parse_snapshot(body string, input SearchQuery) !SearchPage {
	res := json2.decode[SnapshotData](body) or { return ServiceError{ kind: .invalid_response } }
	check_api_status(res.meta.status)!
	total := res.meta.total_count or { return ServiceError{ kind: .invalid_response } }
	rows := res.data or { return ServiceError{ kind: .invalid_response } }
	if total < 0 || rows.len > input.limit || i64(rows.len) > total {
		return ServiceError{ kind: .invalid_response }
	}
	mut videos := []Video{cap: rows.len}
	for row in rows {
		if valid_video_id(row.id) && row.title != '' {
			videos << row.video()
		}
	}
	offset := input.offset + input.limit
	next := if offset < total && offset <= 100_000 { ?int(offset) } else { none }
	return SearchPage{ videos: videos, total: total, next_offset: next }
}

// search uses the daily Snapshot Search index and the public catalog for popularity.
pub fn (c Client) search(input SearchQuery) !SearchPage {
	if input.sort == .popular {
		return c.search_popular(input)
	}
	return c.search_snapshot(input)
}

// search_snapshot uses the documented public Snapshot Search v2 API.
pub fn (c Client) search_snapshot(input SearchQuery) !SearchPage {
	params := snapshot_query(input)!
	body := c.get(snapshot_host, snapshot_path, params)!
	return parse_snapshot(body, input)
}

// snapshot_video looks up one exact content ID in the daily public index.
// A successful miss only means that the index has no entry for that ID.
pub fn (c Client) snapshot_video(id string) !Video {
	if !valid_video_id(id) {
		return ServiceError{
			kind: .invalid_input
		}
	}
	body := c.get(snapshot_host, snapshot_path, {
		'q':                     ''
		'filters[contentId][0]': id
		'fields':                snapshot_fields
		'_sort':                 '-startTime'
		'_offset':               '0'
		'_limit':                '1'
		'_context':              app_name
	})!
	page := parse_snapshot(body, SearchQuery{ limit: 1 })!
	if page.total == 0 {
		return ServiceError{
			kind: .snapshot_miss
		}
	}
	if page.total != 1 || page.videos.len != 1 || page.videos[0].id != id {
		return ServiceError{
			kind: .invalid_response
		}
	}
	return page.videos[0]
}
