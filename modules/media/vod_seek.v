module media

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

struct VodStreamSeek {
	generation  u64
	target      VodTime
	audio_from  i64
	video_index int
	audio_index int
mut:
	video_pending bool
	audio_pending bool
	video_primed  bool
	video_start   VodSeekVideoStart
	first_audio   ?AudioFrame
}

// new_split_vod_seek starts from the supplied fragment candidates. It needs
// an IDR followed by sufficient video preroll, and a complete AAC AU directly
// before the target AU in the selected audio fragment. Expose only events at
// or after the target. Each request echoes the candidate's generation.
pub fn new_split_vod_seek(video SplitVodRendition, audio SplitVodRendition, point VodSeekPoint) !SplitVodStream {
	if point.generation == 0 || point.target.ticks < 0 || point.target.timescale == 0
		|| point.video_segment < 0 || point.video_segment >= video.playlist.segments.len
		|| point.audio_segment < 0 || point.audio_segment >= audio.playlist.segments.len {
		return error('invalid split VOD seek point')
	}
	mut stream := new_split_vod_stream(video, audio)!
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

fn (mut s SplitVodStream) prepare_seek_audio(samples []Sample) !int {
	tick := s.seek.audio_from
	for index, sample in samples {
		if tick < sample.pts || tick >= sample.pts + i64(sample.duration) {
			continue
		}
		if index == 0 {
			return error('split VOD seek needs the preceding AAC access unit in the candidate fragment')
		}
		// The saved tail of this decoder's filterbank uses only the current
		// AU's window shape. The previous shape affects its discarded head.
		// With PNS disabled, no earlier state affects the new tail.
		mut decoder := s.aac
		decoder.decode_unit(samples[index - 1], false)!
		frame := decoder.decode_unit(sample, false)!
		offset := int(tick - sample.pts) * frame.channels
		s.seek.first_audio = AudioFrame{
			...frame
			pts: tick
			pcm: frame.pcm[offset..]
		}
		s.aac = decoder
		s.audio_decoded += 2
		return index
	}
	return error('split VOD seek target is outside the candidate AAC fragment')
}
