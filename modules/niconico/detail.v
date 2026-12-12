module niconico

import encoding.xml
import strconv

fn child_nodes(parent xml.XMLNode, name string) []xml.XMLNode {
	mut nodes := []xml.XMLNode{}
	for child in parent.children {
		if child is xml.XMLNode && child.name == name {
			nodes << child
		}
	}
	return nodes
}

fn direct_text(node xml.XMLNode) string {
	mut parts := []string{}
	for child in node.children {
		match child {
			string { parts << (xml.unescape_text(child) or { child }) }
			xml.XMLCData { parts << child.text }
			else {}
		}
	}
	return parts.join('')
}

fn field(node xml.XMLNode, name string) string {
	for child in node.children {
		if child is xml.XMLNode && child.name == name {
			return direct_text(child)
		}
	}
	return ''
}

fn nonnegative(raw string) ?i64 {
	value := strconv.parse_int(raw, 10, 64) or { return none }
	if value < 0 {
		return none
	}
	return value
}

fn duration_seconds(raw string) ?i64 {
	parts := raw.split(':')
	if parts.len !in [2, 3] {
		return none
	}
	mut seconds := i64(0)
	for index, part in parts {
		value := nonnegative(part)?
		if (index > 0 && value >= 60) || value > 100_000_000 {
			return none
		}
		seconds = seconds * 60 + value
	}
	return seconds
}

fn localized_tags(thumb xml.XMLNode) ?[]string {
	mut names := []string{}
	mut found := false
	for group in child_nodes(thumb, 'tags') {
		if group.attributes['domain'] !in ['', 'jp'] {
			continue
		}
		found = true
		for tag in child_nodes(group, 'tag') {
			names << direct_text(tag)
		}
	}
	return if found { ?[]string(tag_names(names)) } else { none }
}

fn video_publisher(thumb xml.XMLNode) ?Publisher {
	if user := publisher_info(.user, field(thumb, 'user_id'), field(thumb, 'user_nickname')) {
		return user
	}
	return publisher_info(.channel, field(thumb, 'ch_id'), field(thumb, 'ch_name'))
}

fn parse_video_detail(body string, expected_id string) !Video {
	if body.contains('<!DOCTYPE') {
		return ServiceError{ kind: .invalid_response }
	}
	doc := xml.XMLDocument.from_string(body) or { return ServiceError{ kind: .invalid_response } }
	if doc.root.name != 'nicovideo_thumb_response' {
		return ServiceError{ kind: .invalid_response }
	}
	match doc.root.attributes['status'] {
		'fail' {
			errors := child_nodes(doc.root, 'error')
			if errors.len == 1 && field(errors[0], 'code') in ['DELETED', 'NOT_FOUND', 'PRIVATE',
				'COMMUNITY'] {
				return ServiceError{ kind: .unavailable }
			}
			return ServiceError{ kind: .service }
		}
		'ok' {}
		else { return ServiceError{ kind: .invalid_response } }
	}
	thumbs := child_nodes(doc.root, 'thumb')
	if thumbs.len != 1 {
		return ServiceError{ kind: .invalid_response }
	}
	thumb := thumbs[0]
	title := field(thumb, 'title')
	if field(thumb, 'video_id') != expected_id || title == '' {
		return ServiceError{ kind: .invalid_response }
	}
	return Video{
		id:               expected_id
		title:            title
		description:      field(thumb, 'description')
		thumbnail_url:    thumbnail_url(field(thumb, 'thumbnail_url'))
		posted_at:        field(thumb, 'first_retrieve')
		duration_seconds: duration_seconds(field(thumb, 'length'))
		views:            nonnegative(field(thumb, 'view_counter'))
		comments:         nonnegative(field(thumb, 'comment_num'))
		mylists:          nonnegative(field(thumb, 'mylist_counter'))
		tags:             localized_tags(thumb)
		publisher:        video_publisher(thumb)
	}
}

// video_detail retrieves the public thumbnail metadata for a video ID.
pub fn (c Client) video_detail(id string) !Video {
	resource(.video, id)!
	body := c.get(legacy_host, '/api/getthumbinfo/${id}', {})!
	return parse_video_detail(body, id)
}
