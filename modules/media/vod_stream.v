module media

pub const split_vod_video_budget = 12
const split_vod_stream_fragment_cap = 256 * 1024

pub struct VodStreamNeed {
pub:
	codec   Codec
	segment Segment
}

// VodStreamBlocked says the next event needs more unreserved picture slots.
// No samples are decoded to produce this event.
pub struct VodStreamBlocked {
pub:
	video_slots int
}

pub struct VodStreamVideo {
pub:
	frame    VideoFrame
	dts      i64
	duration u32
}

pub struct VodStreamAudio {
pub:
	frame    AudioFrame
	dts      i64
	duration u32
}

pub struct VodStreamEnd {
pub:
	overlap VodSpan
}

pub type VodStreamEvent = VodStreamAudio
	| VodStreamBlocked
	| VodStreamEnd
	| VodStreamNeed
	| VodStreamVideo

pub struct VodStreamStats {
pub:
	video_decoded       int
	audio_decoded       int
	video_held          int
	video_in_flight_max int
	avc_dpb_max         int
}

struct VodSampleOrder {
	decode_index int
	pts          i64
}

struct VodStreamChunk {
	samples []Sample
	order   []VodSampleOrder
mut:
	next    int
	decoded int
}

fn vod_sample_order(samples []Sample, codec Codec, rate int) ![]VodSampleOrder {
	mut order := []VodSampleOrder{cap: samples.len}
	for i, sample in samples {
		if codec == .aac
			&& u64(sample.duration) * u64(rate) != u64(sample.timescale) * aac_frame_samples {
			return error('split VOD streaming requires whole AAC access units')
		}
		order << VodSampleOrder{i, sample.pts}
	}
	if codec == .avc {
		order.sort(a.pts < b.pts)
		mut decoded := 0
		for presented, entry in order {
			if entry.decode_index >= decoded {
				decoded = entry.decode_index + 1
			}
			if decoded - presented > split_vod_video_budget {
				return error('split VOD fragment exceeds the presentation picture budget')
			}
		}
	}
	return order
}

struct VodQueuedPicture {
	decode_index int
	frame        VideoFrame
}

pub struct SplitVodStream {
mut:
	video         SplitVodRendition
	audio         SplitVodRendition
	avc           AvcDecoder
	aac           AacDecoder
	video_chunk   VodStreamChunk
	audio_chunk   VodStreamChunk
	request       ?VodStreamNeed
	pictures      [split_vod_video_budget]VodQueuedPicture
	held          int
	picture_peak  int
	dpb_peak      int
	video_decoded int
	audio_decoded int
	failure       string
}

// new_split_vod_stream takes two fresh renditions with a shared source clock
// epoch. The stream is single-owner. A caller must stop and discard a stream
// before replacing it, including any fragment requests or outputs it owns.
pub fn new_split_vod_stream(video SplitVodRendition, audio SplitVodRendition) !SplitVodStream {
	if video.index != 0 || audio.index != 0 {
		return error('split VOD streaming needs two fresh renditions')
	}
	avc := new_avc_decoder(video.track()!)!
	aac := new_aac_decoder(audio.track()!)!
	if video.playlist.segments[0].discontinuity_sequence != audio.playlist.segments[0].discontinuity_sequence {
		return error('split VOD renditions have different discontinuity sequences')
	}
	return SplitVodStream{
		video: video
		audio: audio
		avc:   avc
		aac:   aac
	}
}

pub fn (s &SplitVodStream) stats() VodStreamStats {
	return VodStreamStats{
		video_decoded:       s.video_decoded
		audio_decoded:       s.audio_decoded
		video_held:          s.held
		video_in_flight_max: s.picture_peak
		avc_dpb_max:         s.dpb_peak
	}
}

// source_start returns the PTS of the first sample in presentation order,
// once the first fragment of the lane has been validated.
pub fn (s &SplitVodStream) source_start(codec Codec) ?VodTime {
	r := if codec == .avc { s.video } else { s.audio }
	if r.index == 0 {
		return none
	}
	return VodTime{r.pts_from, r.init.tracks[0].timescale}
}

// lane_drained reports whether all events of the selected lane have been
// handed to the caller. The caller may still hold an event from that lane.
pub fn (s &SplitVodStream) lane_drained(codec Codec) bool {
	if codec == .avc {
		return s.video.index > 0 && s.video.next_segment() == none && s.video_chunk.order.len == 0
	}
	return s.audio.index > 0 && s.audio.next_segment() == none && s.audio_chunk.order.len == 0
}

struct VodStreamHead {
	codec   Codec
	time    VodTime
	unknown bool
	need    ?VodStreamNeed
}

fn vod_stream_head(r &SplitVodRendition, chunk &VodStreamChunk, codec Codec) ?VodStreamHead {
	if chunk.next < chunk.order.len {
		sample := chunk.samples[chunk.order[chunk.next].decode_index]
		return VodStreamHead{
			codec: codec
			time:  VodTime{sample.pts, sample.timescale}
		}
	}
	segment := r.next_segment() or { return none }
	return VodStreamHead{
		codec:   codec
		time:    VodTime{r.pts_end, r.init.tracks[0].timescale}
		unknown: r.index == 0
		need:    VodStreamNeed{codec, segment}
	}
}

fn earlier_vod_head(video VodStreamHead, audio VodStreamHead) VodStreamHead {
	if video.unknown {
		return video
	}
	if audio.unknown || vod_time_before(audio.time, video.time) {
		return audio
	}
	if !vod_time_before(video.time, audio.time) {
		if _ := audio.need {
			return audio
		}
	}
	return video
}

// pull returns one event in source presentation order. video_slots is the
// total room remaining after subtracting caller-held pictures from 12. It
// includes the stream's held and newly decoded pictures. Keep at least the
// returned blocked event's slot count free before polling again.
pub fn (mut s SplitVodStream) pull(video_slots int) !VodStreamEvent {
	if s.failure != '' {
		return error(s.failure)
	}
	if video_slots < s.held || video_slots > split_vod_video_budget {
		return error('invalid split VOD presentation slot count')
	}
	if request := s.request {
		return request
	}
	video := vod_stream_head(&s.video, &s.video_chunk, .avc)
	audio := vod_stream_head(&s.audio, &s.audio_chunk, .aac)
	mut head := VodStreamHead{}
	if v := video {
		head = if a := audio { earlier_vod_head(v, a) } else { v }
	} else if a := audio {
		head = a
	} else {
		return VodStreamEnd{split_vod_overlap(s.video, s.audio)!}
	}
	if need := head.need {
		s.request = need
		return need
	}
	if head.codec == .avc {
		return s.pull_video(video_slots)
	}
	return s.pull_audio()
}

// supply accepts only the current request. Demux and budget failures leave
// the request active and consume no decoder state.
pub fn (mut s SplitVodStream) supply(need VodStreamNeed, data []u8) ! {
	request := s.request or { return error('split VOD stream has no pending fragment request') }
	if need.codec != request.codec || need.segment.sequence != request.segment.sequence
		|| need.segment.uri != request.segment.uri {
		return error('split VOD fragment does not match the pending request')
	}
	if data.len > split_vod_stream_fragment_cap {
		return error('split VOD stream fragment exceeds 256 KiB')
	}
	if request.codec == .avc {
		mut cursor := s.video
		samples := cursor.demux_next(data)!
		order := vod_sample_order(samples, .avc, 0)!
		s.video_chunk = VodStreamChunk{
			samples: samples
			order:   order
		}
		s.video = cursor
	} else {
		mut cursor := s.audio
		samples := cursor.demux_next(data)!
		order := vod_sample_order(samples, .aac, s.aac.config.rate)!
		s.audio_chunk = VodStreamChunk{
			samples: samples
			order:   order
		}
		s.audio = cursor
	}
	s.request = none
}

fn (mut s SplitVodStream) pull_video(video_slots int) !VodStreamEvent {
	target := s.video_chunk.order[s.video_chunk.next].decode_index
	from := s.video_chunk.decoded
	required := s.held + if target >= from { target - from + 1 } else { 0 }
	if required > video_slots {
		return VodStreamBlocked{required}
	}
	for i in from .. target + 1 {
		frame := s.avc.decode(s.video_chunk.samples[i]) or {
			s.failure = err.msg()
			return err
		}
		s.pictures[s.held] = VodQueuedPicture{i, frame}
		s.held++
		s.video_decoded++
		s.video_chunk.decoded++
		if s.held > s.picture_peak {
			s.picture_peak = s.held
		}
		if reference := s.avc.reference {
			if reference.count > s.dpb_peak {
				s.dpb_peak = reference.count
			}
		}
	}
	sample := s.video_chunk.samples[target]
	for slot in 0 .. s.held {
		picture := s.pictures[slot]
		if picture.decode_index == target {
			s.held--
			s.pictures[slot] = s.pictures[s.held]
			s.pictures[s.held] = VodQueuedPicture{}
			s.video_chunk.next++
			if s.video_chunk.next == s.video_chunk.order.len {
				s.video_chunk = VodStreamChunk{}
			}
			return VodStreamVideo{picture.frame, sample.dts, sample.duration}
		}
	}
	s.failure = 'split VOD stream lost a presentation picture'
	return error(s.failure)
}

fn (mut s SplitVodStream) pull_audio() !VodStreamEvent {
	sample := s.audio_chunk.samples[s.audio_chunk.next]
	frame := s.aac.decode(sample) or {
		s.failure = err.msg()
		return err
	}
	s.audio_decoded++
	s.audio_chunk.next++
	if s.audio_chunk.next == s.audio_chunk.samples.len {
		s.audio_chunk = VodStreamChunk{}
	}
	return VodStreamAudio{frame, sample.dts, sample.duration}
}
