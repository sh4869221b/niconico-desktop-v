module niconico

pub enum ResourceKind {
	video
	publisher
	publisher_mylists
	mylist
	publisher_series
	series
}

pub struct Resource {
pub:
	kind ResourceKind
	id   string
}

fn valid_numeric_id(id string) bool {
	if id.len == 0 || id.len > 12 || id[0] == `0` {
		return false
	}
	for b in id {
		if b < `0` || b > `9` {
			return false
		}
	}
	return true
}

fn valid_video_id(id string) bool {
	return id.len > 2 && id[..2] in ['sm', 'nm', 'so'] && valid_numeric_id(id[2..])
}

fn resource(kind ResourceKind, id string) !Resource {
	valid := if kind == .video { valid_video_id(id) } else { valid_numeric_id(id) }
	if !valid {
		return ServiceError{ kind: .invalid_input }
	}
	return Resource{ kind: kind, id: id }
}

// videos_resource returns a typed destination for the supported public user catalog.
pub fn (p Publisher) videos_resource() ?Resource {
	if p.kind != .user {
		return none
	}
	return resource(.publisher, p.id) or { none }
}

// parse_resource accepts a canonical video ID or a supported official HTTPS link.
// Query and fragment data from shared links are discarded.
pub fn parse_resource(input string) !Resource {
	if input.len > 8192 {
		return ServiceError{ kind: .invalid_input }
	}
	if valid_video_id(input) {
		return resource(.video, input)
	}
	target := input.all_before('?').all_before('#')
	if !target.starts_with('https://') {
		return ServiceError{ kind: .invalid_input }
	}
	authority_and_path := target['https://'.len..]
	host := authority_and_path.all_before('/')
	path := authority_and_path.all_after('/')
	if host == 'nico.ms' {
		if path.starts_with('series/') {
			return resource(.series, path['series/'.len..])
		}
		return resource(.video, path)
	}
	if host !in ['www.nicovideo.jp', 'nicovideo.jp', 'sp.nicovideo.jp', 'video.nicovideo.jp'] {
		return ServiceError{ kind: .invalid_input }
	}
	parts := path.split('/')
	if parts.len == 2 {
		match parts[0] {
			'watch' { return resource(.video, parts[1]) }
			'mylist' { return resource(.mylist, parts[1]) }
			'series' { return resource(.series, parts[1]) }
			'user' { return resource(.publisher, parts[1]) }
			else {}
		}
	} else if parts.len == 3 && parts[0] == 'user' {
		match parts[2] {
			'video' { return resource(.publisher, parts[1]) }
			'mylist' { return resource(.publisher_mylists, parts[1]) }
			'series' { return resource(.publisher_series, parts[1]) }
			else {}
		}
	} else if parts.len == 4 && parts[0] == 'user' && valid_numeric_id(parts[1]) {
		match parts[2] {
			'series' { return resource(.series, parts[3]) }
			'mylist' { return resource(.mylist, parts[3]) }
			else {}
		}
	}
	return ServiceError{ kind: .invalid_input }
}

pub fn (r Resource) url() !string {
	resource(r.kind, r.id)!
	path := match r.kind {
		.video { 'watch/${r.id}' }
		.publisher { 'user/${r.id}/video' }
		.publisher_mylists { 'user/${r.id}/mylist' }
		.mylist { 'mylist/${r.id}' }
		.publisher_series { 'user/${r.id}/series' }
		.series { 'series/${r.id}' }
	}
	return 'https://www.nicovideo.jp/${path}'
}

// thumbnail_url checks the CDN and path independently of the metadata endpoint.
fn thumbnail_url(raw string) string {
	if raw.len > 2048 {
		return ''
	}
	// Historical metadata can contain the same CDN URL with HTTP.
	url := if raw.starts_with('http://') { 'https://' + raw['http://'.len..] } else { raw }
	prefix := if url.starts_with('https://nicovideo.cdn.nimg.jp/thumbnails/') {
		'https://nicovideo.cdn.nimg.jp/thumbnails/'
	} else if url.starts_with('https://img.cdn.nimg.jp/s/nicovideo/thumbnails/') {
		'https://img.cdn.nimg.jp/s/nicovideo/thumbnails/'
	} else {
		return ''
	}
	path := url[prefix.len..].all_before('?')
	if path.len == 0 || '..' in path.split('/') || '.' in path.split('/') || path.contains('%') {
		return ''
	}
	for b in url {
		if b < 33 || b > 126 || b in [`#`, `\\`, `"`, `<`, `>`] {
			return ''
		}
	}
	return url
}
