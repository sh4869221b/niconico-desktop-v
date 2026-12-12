module main

import app
import niconico
import time

const lookup_timeout = u64(9 * time.second)

enum LookupKind {
	search
	resource
}

struct LookupRequest {
	kind       LookupKind
	generation u64
	query      niconico.SearchQuery
	target     niconico.Resource
}

struct LookupReply {
	request  LookupRequest
	status   app.LookupStatus
	videos   []app.Video
	total    i64
	next_offset ?int
	finished u64
}

struct Lookup {
mut:
	state   app.RequestState
	reply   chan LookupReply = chan LookupReply{cap: 1}
	pending ?LookupRequest
	active  bool
}

fn (mut lookup Lookup) start(client niconico.Client, request LookupRequest) {
	generation := lookup.state.begin(time.sys_mono_now(), lookup_timeout)
	lookup.pending = LookupRequest{
		...request
		generation: generation
	}
	lookup.dispatch(client)
}

fn (mut lookup Lookup) cancel() {
	lookup.state.cancel()
	lookup.pending = none
}

fn (mut lookup Lookup) dispatch(client niconico.Client) {
	if lookup.active || lookup.state.status != .loading {
		return
	}
	request := lookup.pending or { return }
	lookup.pending = none
	lookup.active = true
	spawn run_lookup(client, request, lookup.reply)
}

fn (mut lookup Lookup) poll(client niconico.Client) ?LookupReply {
	mut accepted := ?LookupReply(none)
	select {
		result := <-lookup.reply {
			lookup.active = false
			if lookup.state.complete(result.request.generation, result.finished, result.status) {
				accepted = result
			}
		}
		else {}
	}
	lookup.state.expire(time.sys_mono_now())
	if lookup.state.status != .loading {
		lookup.pending = none
	}
	lookup.dispatch(client)
	return accepted
}

fn run_lookup(client niconico.Client, req LookupRequest, replies chan LookupReply) {
	result := load(client, req) or {
		replies <- LookupReply{
			request:  req
			status:   service_status(err)
			finished: time.sys_mono_now()
		}
		return
	}
	replies <- result
}

fn load(client niconico.Client, req LookupRequest) !LookupReply {
	match req.kind {
		.search {
			page := client.search_snapshot(req.query)!
			return LookupReply{
				request:  req
				status:   if page.videos.len == 0 { .empty } else { .ready }
				videos:   page.videos.map(display_video(it))
				total:    page.total
				next_offset: page.next_offset
				finished: time.sys_mono_now()
			}
		}
		.resource {
			if req.target.kind == .publisher {
				return lookup_publisher(client, req)
			}
			if req.target.kind != .video {
				return LookupReply{
					request:  req
					status:   .unsupported
					finished: time.sys_mono_now()
				}
			}
			video := client.snapshot_video(req.target.id)!
			return LookupReply{
				request:  req
				status:   .ready
				videos:   [display_video(video)]
				total:    1
				finished: time.sys_mono_now()
			}
		}
	}
}

fn lookup_publisher(client niconico.Client, req LookupRequest) !LookupReply {
	offset := req.query.offset
	size := req.query.limit
	if size < 1 || offset < 0 || offset % size != 0 || offset > 100_000 {
		return error('invalid publisher page')
	}
	page := client.publisher_videos(req.target.id, niconico.PageRequest{page: offset / size + 1, size: size})!
	mut videos := []app.Video{cap: page.videos.items.len}
	for slot in page.videos.items {
		if video := slot.video { videos << display_video(video) }
	}
	return LookupReply{
		request: req
		status: if videos.len == 0 { .empty } else { .ready }
		videos: videos
		total: page.videos.total or { i64(-1) }
		next_offset: if page.videos.has_next && offset + size <= 100_000 { ?int(offset + size) } else { none }
		finished: time.sys_mono_now()
	}
}

fn display_video(video niconico.Video) app.Video {
	publisher_label := if publisher := video.publisher {
		if publisher.name != '' {
			publisher.name
		} else if publisher.kind == .channel {
			'チャンネル ch' + publisher.id
		} else {
			'ユーザーID ' + publisher.id
		}
	} else {
		''
	}
	return app.Video{
		id:          video.id
		title:       video.title
		description: video.description
		tags:        video.tags or { []string{} }
		posted_at:   video.posted_at
		thumbnail_url: video.thumbnail_url
		publisher_label: publisher_label
		publisher_videos: if publisher := video.publisher { publisher.videos_resource() } else { none }
		views: video.views
		comments: video.comments
	}
}

fn service_status(err IError) app.LookupStatus {
	if err is niconico.ServiceError {
		return match err.kind {
			.transport { .network_error }
			.timeout { .timeout }
			.unavailable { .unavailable }
			.access_denied { .access_denied }
			.rate_limited { .rate_limited }
			.unsupported_sort { .unsupported }
			.snapshot_miss { .empty }
			else { .failed }
		}
	}
	return .failed
}

fn stream_decimal(value string, limit int) !int {
	if value.len == 0 || value.len > 9 {
		return error('invalid decimal field')
	}
	mut result := 0
	for digit in value {
		if digit < `0` || digit > `9` {
			return error('invalid decimal field')
		}
		result = result * 10 + int(digit - `0`)
		if result > limit {
			return error('decimal field exceeds limit')
		}
	}
	return result
}
