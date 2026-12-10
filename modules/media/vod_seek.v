module media

import crypto.sha256

// VodSeekPoint names candidate fragment indices (zero-based per rendition)
// and a target on their shared source clock. Each candidate in a caller's
// request domain must have a distinct, nonzero generation.
pub struct VodSeekPoint {
pub:
	target        VodTime
	video_segment int
	audio_segment int
	generation    u64
}

struct VodSeekVideoStart {
	presentation_index int
	slots              int
}

struct VodSeekAudioBoundary {
	start  i64
	digest []u8
	tag    u32
}

struct VodStreamSeek {
	generation  u64
	target      VodTime
	audio_from  i64
	video_index int
	audio_index int
mut:
	video_pending     bool
	audio_pending     bool
	video_primed      bool
	video_start       VodSeekVideoStart
	first_audio       ?AudioFrame
	audio_boundary    ?VodSeekAudioBoundary
	audio_preroll     ?Sample
	boundary_requests u64
}

// new_split_vod_seek starts from the supplied fragment candidates. It needs
// an IDR followed by sufficient video preroll, and a complete AAC AU directly
// before the target AU. For a fragment's first AU, the immediately preceding
// fragment can provide that preroll. Expose only events at or after the target.
// Each request echoes the candidate's generation.
pub fn new_split_vod_seek(video SplitVodRendition, audio SplitVodRendition, point VodSeekPoint) !SplitVodStream {
	return open_split_vod_seek(video, audio, point, SplitVodStreamOptions{}, false)
}

// new_split_vod_seek_with_linear_edits seeks on the edited presentation clock.
// Both lanes must carry supported linear edits. The normal seek prerequisites,
// including a complete AAC preroll AU, still apply.
pub fn new_split_vod_seek_with_linear_edits(video SplitVodRendition, audio SplitVodRendition, point VodSeekPoint,
	options SplitVodStreamOptions) !SplitVodStream {
	return open_split_vod_seek(video, audio, point, options, true)
}

fn open_split_vod_seek(video SplitVodRendition, audio SplitVodRendition, point VodSeekPoint,
	options SplitVodStreamOptions, allow_edits bool) !SplitVodStream {
	if point.generation == 0 || point.target.ticks < 0 || point.target.timescale == 0
		|| point.video_segment < 0 || point.video_segment >= video.playlist.segments.len
		|| point.audio_segment < 0 || point.audio_segment >= audio.playlist.segments.len {
		return error('invalid split VOD seek point')
	}
	video_edited := video.track()!.linear_edit != none
	audio_edited := audio.track()!.linear_edit != none
	if allow_edits {
		if !video_edited || !audio_edited {
			return error('split VOD edited seek requires linear edits on both renditions')
		}
	} else if video_edited || audio_edited {
		return error('split VOD seek does not support linear edits')
	}
	mut stream := new_split_vod_stream_with_options(video, audio, options)!
	rate := stream.aac.config.rate
	if stream.aac.track.timescale != u32(rate) {
		return error('split VOD seek requires the AAC timescale to match the sample rate')
	}
	stream.seek = VodStreamSeek{
		generation:    point.generation
		target:        point.target
		audio_from:    vod_seek_audio_tick(point.target, rate)!
		video_index:   point.video_segment
		audio_index:   point.audio_segment
		video_pending: true
		audio_pending: true
	}
	return stream
}

fn vod_seek_audio_tick(target VodTime, rate int) !i64 {
	scale := i64(target.timescale)
	seconds := target.ticks / scale
	fraction := (target.ticks % scale * i64(rate) + scale - 1) / scale
	if seconds > (max_timestamp - fraction) / i64(rate) {
		return error('split VOD seek audio target exceeds timestamp bounds')
	}
	return seconds * i64(rate) + fraction
}

fn vod_seek_verify_video(samples []Sample, order []VodSampleOrder, length_size int,
	target VodTime) !VodSeekVideoStart {
	first := samples[0]
	nal := avc_sample_nal(first, length_size)!
	if nal[0] & 31 != 5 || order[0].decode_index != 0 {
		return error('split VOD seek requires an IDR at the first presentation time')
	}
	if vod_time_before(target, VodTime{first.pts, first.timescale}) {
		return error('split VOD seek target precedes the candidate IDR')
	}
	mut decoded, mut required := 0, 0
	for index, entry in order {
		if entry.decode_index >= decoded {
			decoded = entry.decode_index + 1
		}
		if decoded - index > required {
			required = decoded - index
		}
		if !vod_time_before(VodTime{entry.pts, first.timescale}, target) {
			return VodSeekVideoStart{index, required}
		}
	}
	return error('split VOD seek target has no picture in the candidate fragment')
}

fn (mut s SplitVodStream) preroll_video(video_slots int) !int {
	start := s.seek.video_start
	if start.slots > video_slots {
		return start.slots
	}
	for s.video_chunk.next < start.presentation_index {
		// The compressed PTS/DTS order reserved all preroll slots up front.
		event := s.pull_video(video_slots)!
		if event is VodStreamBlocked {
			return error('split VOD seek exceeded its reserved preroll slots')
		}
	}
	target := s.video_chunk.order[start.presentation_index].decode_index
	if s.decode_video_through(target, video_slots)! > 0 {
		return error('split VOD seek exceeded its reserved target slots')
	}
	s.seek.video_primed = true
	return 0
}

fn (s &SplitVodStream) seek_audio_index(samples []Sample) !int {
	tick := s.seek.audio_from
	for index, sample in samples {
		if tick >= sample.pts && tick < sample.pts + i64(sample.duration) {
			return index
		}
	}
	return error('split VOD seek target is outside the candidate AAC fragment')
}

fn (mut s SplitVodStream) prepare_seek_audio(preroll Sample, sample Sample) ! {
	// The previous shape affects only the discarded head of the preroll AU.
	// With PNS excluded, the saved tail uses only the preroll AU itself.
	mut decoder := s.aac
	decoder.decode_unit(preroll, false)!
	frame := decoder.decode_unit(sample, false)!
	tick := s.seek.audio_from
	offset := int(tick - sample.pts) * frame.channels
	// Seek requires native AAC sample ticks. The final AU may decode 1024
	// samples but have a shorter, validated presentation interval.
	end := int(sample.duration) * frame.channels
	s.seek.first_audio = AudioFrame{
		...frame
		pts: tick
		pcm: frame.pcm[offset..end]
	}
	s.aac = decoder
	s.audio_decoded += 2
}

fn (mut s SplitVodStream) require_seek_audio() !VodStreamNeed {
	mut index := s.seek.audio_index
	mut request_id := u64(0)
	if s.seek.audio_boundary != none {
		if s.seek.audio_preroll == none {
			index--
		}
		if s.seek.boundary_requests == u64(-1) {
			return error('split VOD seek exhausted boundary request IDs')
		}
		s.seek.boundary_requests++
		request_id = s.seek.boundary_requests
	}
	return s.require_fragment(.aac, s.audio.playlist.segments[index], request_id)
}

fn (mut s SplitVodStream) inspect_audio_boundary(data []u8, first Sample) ! {
	index := s.seek.audio_index
	if index == 0 {
		return error('split VOD seek requires a preceding AAC fragment')
	}
	previous := s.audio.playlist.segments[index - 1]
	target := s.audio.playlist.segments[index]
	if previous.init_uri != target.init_uri || target.discontinuity
		|| previous.discontinuity_sequence != target.discontinuity_sequence
		|| previous.sequence == u64(-1) || previous.sequence + 1 != target.sequence {
		return error('split VOD seek requires an adjacent AAC fragment under the same initialization')
	}
	// Check the AU and record its tag without keeping its bytes or PCM.
	mut decoder := s.aac
	decoder.decode_unit(first, false)!
	tag := decoder.audio_tag or { return error('split VOD seek AAC target has no audio tag') }
	s.seek.audio_boundary = VodSeekAudioBoundary{first.pts, sha256.sum(data), tag}
}

fn (b &VodSeekAudioBoundary) matches(data []u8) bool {
	return b.digest == sha256.sum(data)
}

fn (mut s SplitVodStream) save_boundary_preroll(data []u8, boundary VodSeekAudioBoundary) ! {
	mut cursor := s.audio
	cursor.index = s.seek.audio_index - 1
	samples := cursor.demux_from(data, true)!
	vod_sample_order(samples, .aac, s.aac.config.rate, false)!
	last := samples.last()
	if last.pts + i64(last.duration) != boundary.start
		|| last.dts + i64(last.duration) != boundary.start {
		return error('split VOD seek preceding AAC fragment is not contiguous with the target')
	}
	mut decoder := s.aac
	decoder.decode_unit(last, false)!
	tag := decoder.audio_tag or { return error('split VOD seek AAC preroll has no audio tag') }
	if tag != boundary.tag {
		return error('split VOD seek AAC audio tag changed across the boundary')
	}
	// The demuxer copies each AU independently. Keeping this value retains
	// only its own capped payload, without retaining the preceding fragment.
	s.seek.audio_preroll = last
}

fn (mut s SplitVodStream) discard_boundary_preroll(request VodStreamNeed) {
	if request.request_id != 0 {
		s.seek.audio_preroll = none
		s.request = none
	}
}
