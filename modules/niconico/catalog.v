module niconico

import x.json2

struct ApiPublisher {
	id         string @[raw]
	name       string
	nickname   string
	owner_type string @[json: 'ownerType']
}

fn wire_id(raw string) string {
	if raw.starts_with('"') {
		return json2.decode[string](raw) or { '' }
	}
	return raw
}

fn (owner ApiPublisher) publisher(default_kind PublisherKind) ?Publisher {
	kind := match owner.owner_type {
		'channel' { PublisherKind.channel }
		'user' { PublisherKind.user }
		'' { default_kind }
		else { return none }
	}
	return publisher_info(kind, wire_id(owner.id), if owner.name != '' {
		owner.name
	} else {
		owner.nickname
	})
}

struct ApiCounts {
	view    ?i64
	comment ?i64
	like    ?i64
	mylist  ?i64
}

struct ApiThumbnail {
	url     string
	middle  string @[json: 'middleUrl']
	listing string @[json: 'listingUrl']
}

struct ApiVideo {
	id         string
	title      string
	duration   ?i64
	posted     string @[json: 'registeredAt']
	comment_at string @[json: 'lastCommentTime']
	thumbnail  ApiThumbnail
	masked     bool @[json: 'requireSensitiveMasking']
	owner      ApiPublisher
	count      ApiCounts
	tags       string @[raw]
	tag        string @[raw]
	is_public  ?bool  @[json: 'isPublic']
}

fn catalog_tags(raw string) ?[]string {
	value := json2.decode[json2.Any](raw) or { return none }
	if value is string {
		return tag_names(value.split(' '))
	}
	entries := if value is map[string]json2.Any { value['items'] or { return none } } else { value }
	if entries !is []json2.Any {
		return none
	}
	items := entries.as_array()
	mut names := []string{cap: items.len}
	for entry in items {
		match entry {
			string {
				names << entry
			}
			map[string]json2.Any {
				if name := entry['name'] {
					if name is string {
						names << name
					}
				}
			}
			else {}
		}
	}
	return tag_names(names)
}

fn (row ApiVideo) thumbnail_url() string {
	if row.masked || !(row.is_public or { true }) {
		return ''
	}
	for raw in [row.thumbnail.listing, row.thumbnail.middle, row.thumbnail.url] {
		url := thumbnail_url(raw)
		if url != '' {
			return url
		}
	}
	return ''
}

fn (row ApiVideo) video(fallback_id string) ?Video {
	id := if row.id == '' { fallback_id } else { row.id }
	if !valid_video_id(id) || row.title == '' || !(row.is_public or { true }) {
		return none
	}
	return Video{
		id:               id
		title:            row.title
		thumbnail_url:    row.thumbnail_url()
		thumbnail_masked: row.masked
		posted_at:        row.posted
		last_comment_at:  row.comment_at
		duration_seconds: row.duration
		views:            row.count.view
		comments:         row.count.comment
		likes:            row.count.like
		mylists:          row.count.mylist
		tags:             if tags := catalog_tags(row.tags) {
			?[]string(tags)
		} else {
			catalog_tags(row.tag)
		}
		publisher:        row.owner.publisher(.user)
	}
}

struct ApiItem {
	watch_id  string @[json: 'watchId']
	essential ?ApiVideo
	video     ?ApiVideo
	is_public ?bool @[json: 'isPublic']
}

fn video_slots(rows []ApiItem, is_posting_list bool) []VideoSlot {
	mut slots := []VideoSlot{cap: rows.len}
	for row in rows {
		if !(row.is_public or { true }) {
			slots << VideoSlot{}
			continue
		}
		selected := if is_posting_list { row.essential } else { row.video }
		if item := selected {
			slots << VideoSlot{ video: item.video(row.watch_id) }
		} else {
			slots << VideoSlot{}
		}
	}
	return slots
}

struct ApiPostingData {
	items ?[]ApiItem
	total ?i64  @[json: 'totalCount']
	next  ?bool @[json: 'hasNext']
}

fn catalog_query(page PageRequest) !map[string]string {
	if page.page < 1 || page.page > 100_000 || page.size < 1 || page.size > 100 {
		return ServiceError{ kind: .invalid_input }
	}
	return {
		'page':              page.page.str()
		'pageSize':          page.size.str()
		'sensitiveContents': 'mask'
	}
}

fn catalog_page[T](items []T, req PageRequest, total ?i64, next ?bool, raw_size int) Page[T] {
	has_next := if more := next {
		more
	} else if count := total {
		i64(req.page) * req.size < count
	} else {
		raw_size >= req.size
	}
	return Page[T]{ items: items, total: total, has_next: has_next }
}

fn parse_publisher_videos(body string, id string, req PageRequest) !PublisherVideos {
	data := decode_data[ApiPostingData](body)!
	items := data.items or { return ServiceError{ kind: .invalid_response } }
	videos := video_slots(items, true)
	mut publisher := Publisher{ kind: .user, id: id }
	for slot in videos {
		if video := slot.video {
			if owner := video.publisher {
				if owner.kind == .user && owner.id == id && owner.name != '' {
					publisher = owner
					break
				}
			}
		}
	}
	return PublisherVideos{
		publisher: publisher
		videos:    catalog_page(videos, req, data.total, data.next, items.len)
	}
}

// publisher_videos fetches the public videos of a user, newest first.
pub fn (c Client) publisher_videos(id string, req PageRequest) !PublisherVideos {
	resource(.publisher, id)!
	mut query := catalog_query(req)!
	query['q'] = ''
	query['sortKey'] = 'registeredAt'
	query['sortOrder'] = 'desc'
	query['selectContentType'] = 'long'
	query['_language'] = 'ja-jp'
	body := c.get(catalog_host, '/v3/users/${id}/videos', query)!
	return parse_publisher_videos(body, id, req)
}

struct ApiSearchData {
	items ?[]ApiVideo
	total ?i64  @[json: 'totalCount']
	next  ?bool @[json: 'hasNext']
}

fn parse_popular(body string, input SearchQuery) !SearchPage {
	data := decode_data[ApiSearchData](body)!
	rows := data.items or { return ServiceError{ kind: .invalid_response } }
	total := data.total or { return ServiceError{ kind: .invalid_response } }
	if total < 0 || rows.len > input.limit {
		return ServiceError{ kind: .invalid_response }
	}
	mut videos := []Video{cap: rows.len}
	for row in rows {
		if video := row.video('') {
			videos << video
		}
	}
	offset := input.offset + input.limit
	has_next := data.next or { offset < total }
	return SearchPage{
		videos:      videos
		total:       total
		next_offset: if has_next && offset <= 100_000 { ?int(offset) } else { none }
		source:      .public_catalog
	}
}

fn (c Client) search_popular(input SearchQuery) !SearchPage {
	text := validated_search_text(input)!
	if input.direction != .descending || input.offset % input.limit != 0 {
		return ServiceError{ kind: .invalid_input }
	}
	mut query := catalog_query(PageRequest{ page: input.offset / input.limit + 1, size: input.limit })!
	query['sortKey'] = 'hot'
	query['sortOrder'] = 'none'
	query['selectContentType'] = 'long'
	query['_language'] = 'ja-jp'
	query['channelVideoListingStatus'] = 'included'
	key := if input.mode == .exact_tag { 'tag' } else { 'keyword' }
	query[key] = text
	body := c.get(catalog_host, '/v2/search/video', query)!
	return parse_popular(body, input)
}
