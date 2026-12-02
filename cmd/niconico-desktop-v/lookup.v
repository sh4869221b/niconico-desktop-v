module main

import app
import niconico
import time

const lookup_timeout = u64(9 * time.second)

enum LookupKind {
	search
	resource
	detail
}

struct LookupRequest {
	kind       LookupKind
	generation u64
	query      niconico.SearchQuery
	target     niconico.Resource
	id         string
}

struct LookupReply {
	request  LookupRequest
	status   app.LookupStatus
	videos   []app.Video
	detail   app.Video
	total    i64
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
			page := client.search(req.query)!
			return LookupReply{
				request:  req
				status:   if page.videos.len == 0 { .empty } else { .ready }
				videos:   page.videos.map(display_video(it))
				total:    page.total
				finished: time.sys_mono_now()
			}
		}
		.resource {
			if req.target.kind == .video {
				video := client.video_detail(req.target.id)!
				return LookupReply{
					request:  req
					status:   .ready
					videos:   [display_video(video)]
					total:    1
					finished: time.sys_mono_now()
				}
			}
			page := match req.target.kind {
				.mylist { client.mylist(req.target.id, niconico.PageRequest{})!.videos }
				.publisher { client.publisher_videos(req.target.id, niconico.PageRequest{})!.videos }
				.series { client.series(req.target.id, niconico.PageRequest{})!.videos }
				else { return error('unsupported resource') }
			}

			mut videos := []app.Video{}
			for slot in page.items {
				if video := slot.video {
					videos << display_video(video)
				}
			}
			return LookupReply{
				request:  req
				status:   if videos.len == 0 { .empty } else { .ready }
				videos:   videos
				total:    page.total or { i64(-1) }
				finished: time.sys_mono_now()
			}
		}
		.detail {
			video := client.video_detail(req.id)!
			return LookupReply{
				request:  req
				status:   .ready
				detail:   display_video(video)
				finished: time.sys_mono_now()
			}
		}
	}
}

fn display_video(video niconico.Video) app.Video {
	return app.Video{
		id:          video.id
		title:       video.title
		description: video.description
		tags:        video.tags or { []string{} }
		posted_at:   video.posted_at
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
			else { .failed }
		}
	}
	return .failed
}
