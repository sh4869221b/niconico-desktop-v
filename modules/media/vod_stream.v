module media

pub const split_vod_video_budget = 12
const split_vod_stream_fragment_cap = 256 * 1024
const split_vod_hd_video_fragment_cap = 512 * 1024

pub struct VodStreamNeed {
pub:
	codec      Codec
	segment    Segment
	generation u64
	request_id u64 // Nonzero for boundary bootstrap requests within a seek generation.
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

fn vod_sample_order(samples []Sample, codec Codec, rate int, allow_short_final_aac bool) ![]VodSampleOrder {
	mut order := []VodSampleOrder{cap: samples.len}
	for i, sample in samples {
		if codec == .aac
			&& u64(sample.duration) * u64(rate) != u64(sample.timescale) * aac_frame_samples {
			if !allow_short_final_aac || i != samples.len - 1 || !vod_short_aac_tail(sample, rate) {
				return error('split VOD streaming requires whole AAC access units')
			}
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

// A short presentation interval still wraps a complete decodable AAC access unit.
fn vod_short_aac_tail(sample Sample, rate int) bool {
	return sample.timescale == u32(rate) && sample.duration > 0 && sample.duration < aac_frame_samples
}

struct VodQueuedPicture {
	decode_index int
	frame        VideoFrame
}

pub struct SplitVodStreamOptions {
pub:
	avc AvcDecoderOptions
	// Present only the declared PCM prefix of a short final AAC unit.
	allow_short_final_aac bool
	// Increase only the fragment capacity of an admitted diagnostic HD video track.
	allow_hd_video_fragment_512k bool
}

pub struct SplitVodStream {
	allow_short_final_aac        bool
	allow_hd_video_fragment_512k bool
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
	seek          VodStreamSeek
}

// new_split_vod_stream takes two fresh renditions with a shared source clock
// epoch. The stream is single-owner. A caller must stop and discard a stream
// before replacing it, including any fragment requests or outputs it owns.
pub fn new_split_vod_stream(video SplitVodRendition, audio SplitVodRendition) !SplitVodStream {
	return new_split_vod_stream_with_avc_options(video, audio, AvcDecoderOptions{})
}

// new_split_vod_stream_with_avc_options opens the same bounded stream with an explicit AVC policy.
pub fn new_split_vod_stream_with_avc_options(video SplitVodRendition, audio SplitVodRendition,
	options AvcDecoderOptions) !SplitVodStream {
	return new_split_vod_stream_with_options(video, audio, SplitVodStreamOptions{avc: options})
}

// new_split_vod_stream_with_options enables explicit streaming policies.
pub fn new_split_vod_stream_with_options(video SplitVodRendition, audio SplitVodRendition,
	options SplitVodStreamOptions) !SplitVodStream {
	if video.index != 0 || audio.index != 0 {
		return error('split VOD streaming needs two fresh renditions')
	}
	avc := new_avc_decoder_with_options(video.track()!, options.avc)!
	// Decoder construction already checked the exact size, crop and level.
	if options.allow_hd_video_fragment_512k
		&& (!avc.pps.cabac || avc.sps.mb_width !in [avc_720p_mb_width, avc_1080p_mb_width]) {
		return error('split VOD 512 KiB fragments require an admitted HD AVC video track')
	}
	aac := new_aac_decoder(audio.track()!)!
	if video.playlist.segments[0].discontinuity_sequence != audio.playlist.segments[0].discontinuity_sequence {
		return error('split VOD renditions have different discontinuity sequences')
	}
	return SplitVodStream{
		allow_short_final_aac: options.allow_short_final_aac
		allow_hd_video_fragment_512k: options.allow_hd_video_fragment_512k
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
		need:    VodStreamNeed{
			codec:   codec
			segment: segment
		}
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
	if s.seek.generation != 0 {
		if s.seek.video_pending {
			return s.require_fragment(.avc, s.video.playlist.segments[s.seek.video_index], 0)
		}
		if s.seek.audio_pending {
			return s.require_seek_audio()!
		}
		if !s.seek.video_primed {
			required := s.preroll_video(video_slots)!
			if required > 0 {
				return VodStreamBlocked{required}
			}
		}
	}
	video := vod_stream_head(&s.video, &s.video_chunk, .avc)
	audio := if first := s.seek.first_audio {
		?VodStreamHead(VodStreamHead{
			codec: .aac
			time:  VodTime{first.pts, first.timescale}
		})
	} else {
		vod_stream_head(&s.audio, &s.audio_chunk, .aac)
	}
	mut head := VodStreamHead{}
	if v := video {
		head = if a := audio { earlier_vod_head(v, a) } else { v }
	} else if a := audio {
		head = a
	} else {
		span := split_vod_overlap(s.video, s.audio)!
		return VodStreamEnd{if s.seek.generation != 0 {
			VodSpan{s.seek.target, span.end}
		} else {
			span
		}}
	}
	if need := head.need {
		return s.require_fragment(need.codec, need.segment, 0)
	}
	if head.codec == .avc {
		return s.pull_video(video_slots)
	}
	return s.pull_audio()
}

fn (mut s SplitVodStream) require_fragment(codec Codec, segment Segment, request_id u64) VodStreamNeed {
	need := VodStreamNeed{
		codec:      codec
		segment:    segment
		generation: s.seek.generation
		request_id: request_id
	}
	s.request = need
	return need
}

fn (s &SplitVodStream) checked_fragment_request(need VodStreamNeed) !VodStreamNeed {
	request := s.request or { return error('split VOD stream has no pending fragment request') }
	if need.generation != request.generation || need.request_id != request.request_id
		|| need.codec != request.codec
		|| need.segment.sequence != request.segment.sequence
		|| need.segment.uri != request.segment.uri
		|| (request.request_id != 0 && need.segment.init_uri != request.segment.init_uri) {
		return error('split VOD fragment does not match the pending request')
	}
	return request
}

fn (s &SplitVodStream) lane_fragment_cap(codec Codec) int {
	if codec == .avc && s.allow_hd_video_fragment_512k {
		return split_vod_hd_video_fragment_cap
	}
	return split_vod_stream_fragment_cap
}

// fragment_byte_limit lets the provider bound the response before reading it.
pub fn (s &SplitVodStream) fragment_byte_limit(need VodStreamNeed) !int {
	request := s.checked_fragment_request(need)!
	return s.lane_fragment_cap(request.codec)
}

// supply accepts only the current request. Demux and budget failures consume
// no decoder state. A failed boundary bootstrap clears any saved preroll.
// Pull again to obtain its new predecessor request before retrying.
pub fn (mut s SplitVodStream) supply(need VodStreamNeed, data []u8) ! {
	request := s.checked_fragment_request(need)!
	limit := s.lane_fragment_cap(request.codec)
	if data.len > limit {
		s.discard_boundary_preroll(request)
		return error('split VOD stream fragment exceeds ${limit / 1024} KiB')
	}
	if request.codec == .avc {
		mut cursor := s.video
		if s.seek.video_pending {
			cursor.index = s.seek.video_index
		}
		samples := cursor.demux_from(data, s.seek.video_pending || cursor.index == 0)!
		// A larger HD fragment must not enlarge the effective per-AU limit.
		if samples.any(it.data.len > split_vod_stream_fragment_cap) {
			return error('split VOD AVC access unit exceeds 256 KiB')
		}
		order := vod_sample_order(samples, .avc, 0, false)!
		if s.seek.video_pending {
			s.seek.video_start = vod_seek_verify_video(samples, order, s.avc.length_size,
				s.seek.target)!
		}
		s.video_chunk = VodStreamChunk{
			samples: samples
			order:   order
		}
		s.video = cursor
		s.seek.video_pending = false
	} else {
		s.supply_audio(data) or {
			s.discard_boundary_preroll(request)
			return err
		}
	}
	s.request = none
}

fn (mut s SplitVodStream) supply_audio(data []u8) ! {
	if boundary := s.seek.audio_boundary {
		if s.seek.audio_preroll == none {
			s.save_boundary_preroll(data, boundary)!
			return
		}
		if !boundary.matches(data) {
			return error('split VOD seek AAC target changed between supplies')
		}
	}
	mut cursor := s.audio
	if s.seek.audio_pending {
		cursor.index = s.seek.audio_index
	}
	samples := cursor.demux_from(data, s.seek.audio_pending || cursor.index == 0)!
	allow_tail := s.allow_short_final_aac && cursor.next_segment() == none
	order := vod_sample_order(samples, .aac, s.aac.config.rate, allow_tail)!
	mut next := 0
	if s.seek.audio_pending {
		next = s.seek_audio_index(samples)!
		if next == 0 {
			if preroll := s.seek.audio_preroll {
				s.prepare_seek_audio(preroll, samples[0])!
			} else {
				s.inspect_audio_boundary(data, samples[0])!
				return
			}
		} else {
			s.prepare_seek_audio(samples[next - 1], samples[next])!
		}
	}
	s.seek.audio_boundary = none
	s.seek.audio_preroll = none
	s.audio_chunk = VodStreamChunk{
		samples: samples
		order:   order
		next:    next
	}
	s.audio = cursor
	s.seek.audio_pending = false
}

fn (mut s SplitVodStream) pull_video(video_slots int) !VodStreamEvent {
	target := s.video_chunk.order[s.video_chunk.next].decode_index
	required := s.decode_video_through(target, video_slots)!
	if required > 0 {
		return VodStreamBlocked{required}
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

// Reserve all additional slots before decoding any sample for this picture.
fn (mut s SplitVodStream) decode_video_through(target int, video_slots int) !int {
	from := s.video_chunk.decoded
	required := s.held + if target >= from { target - from + 1 } else { 0 }
	if required > video_slots {
		return required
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
	return 0
}

fn (mut s SplitVodStream) pull_audio() !VodStreamEvent {
	sample := s.audio_chunk.samples[s.audio_chunk.next]
	if first := s.seek.first_audio {
		s.seek.first_audio = none
		s.advance_audio_chunk()
		return VodStreamAudio{first, first.pts, sample.duration - u32(first.pts - sample.pts)}
	}
	frame := s.aac.decode_unit(sample, s.seek.generation == 0) or {
		s.failure = err.msg()
		return err
	}
	s.audio_decoded++
	s.advance_audio_chunk()
	presented := if s.allow_short_final_aac && vod_short_aac_tail(sample, frame.sample_rate) {
		AudioFrame{
			...frame
			pcm: frame.pcm[..int(sample.duration) * frame.channels]
		}
	} else {
		frame
	}
	return VodStreamAudio{presented, sample.dts, sample.duration}
}

fn (mut s SplitVodStream) advance_audio_chunk() {
	s.audio_chunk.next++
	if s.audio_chunk.next == s.audio_chunk.samples.len {
		s.audio_chunk = VodStreamChunk{}
	}
}
