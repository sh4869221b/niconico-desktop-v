module niconico

struct ApiMylist {
	id          string @[raw]
	name        string
	description string
	owner       ApiPublisher
	public      ?bool @[json: 'isPublic']
	count       ?i64  @[json: 'itemsCount']
	total       ?i64  @[json: 'totalItemCount']
	next        ?bool @[json: 'hasNext']
	items       ?[]ApiItem
	samples     []ApiItem @[json: 'sampleItems']
}

struct ApiMylistDirectory {
	mylists ?[]ApiMylist
	total   ?i64  @[json: 'totalCount']
	next    ?bool @[json: 'hasNext']
}

struct ApiMylistDetail {
	mylist ?ApiMylist
}

fn (row ApiMylist) summary(id string, owner ?Publisher) Mylist {
	mut thumbnail := ''
	for sample in row.samples {
		if sample.is_public or { true } {
			if video := sample.video {
				thumbnail = video.thumbnail_url()
				if thumbnail != '' {
					break
				}
			}
		}
	}
	return Mylist{
		id:            id
		name:          row.name
		description:   row.description
		item_count:    if total := row.total { ?i64(total) } else { row.count }
		publisher:     owner
		thumbnail_url: thumbnail
	}
}

fn parse_mylists(body string, user_id string, req PageRequest) !Page[Mylist] {
	data := decode_data[ApiMylistDirectory](body)!
	rows := data.mylists or { return ServiceError{ kind: .invalid_response } }
	mut lists := []Mylist{cap: rows.len}
	for row in rows {
		id := wire_id(row.id)
		if (row.public or { false }) && valid_numeric_id(id) {
			owner := row.owner.publisher(.user) or { Publisher{ kind: .user, id: user_id } }
			lists << row.summary(id, owner)
		}
	}
	return catalog_page(lists, req, data.total, data.next, rows.len)
}

fn parse_mylist(body string, id string, req PageRequest) !MylistDetail {
	data := decode_data[ApiMylistDetail](body)!
	row := data.mylist or { return ServiceError{ kind: .invalid_response } }
	if !(row.public or { true }) {
		return ServiceError{ kind: .unavailable }
	}
	if row.id !in ['', 'null'] && wire_id(row.id) != id {
		return ServiceError{ kind: .invalid_response }
	}
	rows := row.items or { return ServiceError{ kind: .invalid_response } }
	return MylistDetail{
		mylist: row.summary(id, row.owner.publisher(.user))
		videos: catalog_page(video_slots(rows, false), req, row.total, row.next, rows.len)
	}
}

// publisher_mylists fetches a user's directory of public mylists.
pub fn (c Client) publisher_mylists(id string, req PageRequest) !Page[Mylist] {
	resource(.publisher_mylists, id)!
	mut query := catalog_query(req)!
	query['sampleItemCount'] = '1'
	body := c.get(catalog_host, '/v1/users/${id}/mylists', query)!
	return parse_mylists(body, id, req)
}

// mylist fetches a public mylist in the owner's chosen ordering.
pub fn (c Client) mylist(id string, req PageRequest) !MylistDetail {
	resource(.mylist, id)!
	body := c.get(catalog_host, '/v2/mylists/${id}', catalog_query(req)!)!
	return parse_mylist(body, id, req)
}

struct ApiSeries {
	id          string @[raw]
	title       string
	description string
	owner       ApiPublisher
	thumbnail   string @[json: 'thumbnailUrl']
	public      ?bool  @[json: 'isPublic']
}

struct ApiSeriesDirectory {
	items ?[]ApiSeries
	total ?i64  @[json: 'totalCount']
	next  ?bool @[json: 'hasNext']
}

struct ApiSeriesDetail {
	detail ?ApiSeries
	items  ?[]ApiItem
	total  ?i64  @[json: 'totalCount']
	next   ?bool @[json: 'hasNext']
}

fn (row ApiSeries) summary(id string, owner ?Publisher) Series {
	return Series{
		id:            id
		title:         row.title
		description:   row.description
		publisher:     owner
		thumbnail_url: thumbnail_url(row.thumbnail)
	}
}

fn parse_series_directory(body string, user_id string, req PageRequest) !Page[Series] {
	data := decode_data[ApiSeriesDirectory](body)!
	rows := data.items or { return ServiceError{ kind: .invalid_response } }
	mut series := []Series{cap: rows.len}
	for row in rows {
		id := wire_id(row.id)
		if (row.public or { true }) && valid_numeric_id(id) {
			owner := row.owner.publisher(.user) or { Publisher{ kind: .user, id: user_id } }
			series << row.summary(id, owner)
		}
	}
	return catalog_page(series, req, data.total, data.next, rows.len)
}

fn parse_series(body string, id string, req PageRequest) !SeriesDetail {
	data := decode_data[ApiSeriesDetail](body)!
	row := data.detail or { return ServiceError{ kind: .invalid_response } }
	if !(row.public or { true }) {
		return ServiceError{ kind: .unavailable }
	}
	if row.id !in ['', 'null'] && wire_id(row.id) != id {
		return ServiceError{ kind: .invalid_response }
	}
	rows := data.items or { return ServiceError{ kind: .invalid_response } }
	return SeriesDetail{
		series: row.summary(id, row.owner.publisher(.user))
		videos: catalog_page(video_slots(rows, false), req, data.total, data.next, rows.len)
	}
}

// publisher_series fetches the public series directory for a user.
pub fn (c Client) publisher_series(id string, req PageRequest) !Page[Series] {
	resource(.publisher_series, id)!
	body := c.get(catalog_host, '/v1/users/${id}/series', catalog_query(req)!)!
	return parse_series_directory(body, id, req)
}

// series fetches a public series in its server-provided ordering.
pub fn (c Client) series(id string, req PageRequest) !SeriesDetail {
	resource(.series, id)!
	body := c.get(catalog_host, '/v2/series/${id}', catalog_query(req)!)!
	return parse_series(body, id, req)
}
