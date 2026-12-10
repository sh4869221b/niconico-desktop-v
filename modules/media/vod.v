module media

// SplitVodSelection identifies two playlist references from the master. The
// caller owns URI resolution and all I/O.
pub struct SplitVodSelection {
pub:
	video_uri string
	audio_uri string
}

// select_split_vod binds an explicitly selected variant and named external
// audio rendition from its AUDIO group.
pub fn select_split_vod(master Playlist, variant_index int, audio_name string) !SplitVodSelection {
	if master.kind != .master || variant_index < 0 || variant_index >= master.variants.len {
		return error('invalid split VOD variant selection')
	}
	variant := master.variants[variant_index]
	if variant.uri == '' || variant.audio_group == '' || audio_name == '' {
		return error('split VOD requires an explicit external audio selection')
	}
	mut audio_uri := ''
	mut matches := 0
	for rendition in master.audio {
		if rendition.group_id == variant.audio_group && rendition.name == audio_name {
			audio_uri = rendition.uri
			matches++
		}
	}
	if matches != 1 || audio_uri == '' || audio_uri == variant.uri {
		return error('split VOD requires one distinct external audio playlist')
	}
	return SplitVodSelection{
		video_uri: variant.uri
		audio_uri: audio_uri
	}
}

// parse_split_vod_playlist uses the clear fMP4 parser and rejects I-frame-only
// playlists, whose segment timing and synchronization semantics differ.
pub fn parse_split_vod_playlist(input string) !Playlist {
	playlist := parse_playlist(input)!
	for raw in input.split_into_lines() {
		if raw.trim_string_right('\r').all_before(':') == '#EXT-X-I-FRAMES-ONLY' {
			return error('split VOD I-frame-only playlists are unsupported')
		}
	}
	return playlist
}

// split_vod_init_uri checks the finite, single-map profile before the caller
// reads the initialization object. Use parse_split_vod_playlist for raw text.
pub fn split_vod_init_uri(playlist Playlist) !string {
	if playlist.kind != .media || !playlist.end_list || playlist.segments.len == 0
		|| playlist.segments.len > max_playlist_entries {
		return error('split VOD requires a finite media playlist')
	}
	first := playlist.segments[0]
	for segment in playlist.segments {
		if segment.discontinuity || segment.discontinuity_sequence != first.discontinuity_sequence {
			return error('split VOD discontinuities are unsupported')
		}
		if segment.init_uri == '' || segment.init_uri != first.init_uri {
			return error('split VOD requires one initialization map per rendition')
		}
	}
	return first.init_uri
}

pub struct VodTime {
pub:
	ticks     i64
	timescale u32
}

// VodSpan is half-open in source presentation time. Timestamps are not
// rebased per rendition.
pub struct VodSpan {
pub:
	start VodTime
	end   VodTime
}

pub struct SplitVodRendition {
	playlist Playlist
	init     InitSegment
mut:
	index    int
	dts_end  i64
	pts_from i64
	pts_end  i64
}

pub fn new_split_vod_rendition(playlist Playlist, init_data []u8, codec Codec) !SplitVodRendition {
	return open_split_vod_rendition(playlist, init_data, codec, false)
}

// new_split_vod_rendition_with_linear_edit opts into a single leading empty
// edit followed by continuous, unit-rate media, for linear playback only.
pub fn new_split_vod_rendition_with_linear_edit(playlist Playlist, init_data []u8, codec Codec) !SplitVodRendition {
	return open_split_vod_rendition(playlist, init_data, codec, true)
}

fn open_split_vod_rendition(playlist Playlist, init_data []u8, codec Codec, allow_linear_edit bool) !SplitVodRendition {
	split_vod_init_uri(playlist)!
	init := parse_mp4_init(init_data, allow_linear_edit)!
	if init.tracks.len != 1 || init.tracks[0].codec != codec {
		return error('split VOD initialization must contain one matching track')
	}
	return SplitVodRendition{
		playlist: playlist
		init:     init
	}
}

pub fn (r SplitVodRendition) track() !Track {
	return r.init.tracks[0] or { error('uninitialized split VOD rendition') }
}

pub fn (r SplitVodRendition) next_segment() ?Segment {
	return r.playlist.segments[r.index] or { none }
}

struct VodSampleInterval {
	start i64
	end   i64
}

// demux_next validates one segment and returns its samples in decode order.
// On failure the cursor stays at the same segment. The caller should keep a
// separate decoder for each rendition and retain it across segment boundaries.
pub fn (mut r SplitVodRendition) demux_next(data []u8) ![]Sample {
	return r.demux_from(data, r.index == 0)
}

// A seek candidate validates its first fragment independently. Subsequent
// fragments must continue from the validated end of that fragment.
fn (mut r SplitVodRendition) demux_from(data []u8, start bool) ![]Sample {
	if r.index >= r.playlist.segments.len {
		return error('split VOD rendition is already complete')
	}
	track := r.track()!
	mut samples := demux_fragment(r.init, data)!
	if edit := track.linear_edit {
		edit.place(mut samples)!
	}
	if track.codec == .avc && !samples[0].sync {
		return error('split VOD video segment must start at a sync sample')
	}
	mut dts := if start { samples[0].dts } else { r.dts_end }
	mut intervals := []VodSampleInterval{cap: samples.len}
	for sample in samples {
		end_limit := max_timestamp - i64(sample.duration)
		if sample.dts != dts || sample.dts > end_limit || sample.pts > end_limit {
			return error('split VOD invalid or discontinuous decode timeline')
		}
		if track.codec == .aac && sample.pts != sample.dts {
			return error('split VOD AAC composition offsets are unsupported')
		}
		dts += i64(sample.duration)
		intervals << VodSampleInterval{
			start: sample.pts
			end:   sample.pts + i64(sample.duration)
		}
	}
	intervals.sort(a.start < b.start)
	pts_from := intervals[0].start
	// Later seek fragments and AAC predecessors keep the same edit offset,
	// but only the first playlist fragment can establish its source anchor.
	if r.index == 0 {
		if edit := track.linear_edit {
			if pts_from != edit.leading {
				return error('split VOD linear edit does not start at the first presented sample')
			}
		}
	}
	mut pts := if start { pts_from } else { r.pts_end }
	for interval in intervals {
		if interval.start != pts {
			return error('split VOD has a gap or overlap in its presentation timeline')
		}
		pts = interval.end
	}
	if start {
		r.pts_from = pts_from
	}
	r.dts_end = dts
	r.pts_end = pts
	r.index++
	return samples
}

// Compare signed rational timestamps. Splitting off whole seconds prevents
// overflow. The unsigned fractional products both fit in u64.
fn vod_time_before(a VodTime, b VodTime) bool {
	a_scale := i64(a.timescale)
	b_scale := i64(b.timescale)
	a_rem := a.ticks % a_scale
	b_rem := b.ticks % b_scale
	a_sec := a.ticks / a_scale - i64(if a_rem < 0 { 1 } else { 0 })
	b_sec := b.ticks / b_scale - i64(if b_rem < 0 { 1 } else { 0 })
	if a_sec != b_sec {
		return a_sec < b_sec
	}
	a_frac := if a_rem < 0 { a_rem + a_scale } else { a_rem }
	b_frac := if b_rem < 0 { b_rem + b_scale } else { b_rem }
	return u64(a_frac) * u64(b.timescale) < u64(b_frac) * u64(a.timescale)
}

// completed_span reports a rendition's source presentation range after EOF.
pub fn (r SplitVodRendition) completed_span() !VodSpan {
	if r.index == 0 || r.index != r.playlist.segments.len {
		return error('split VOD rendition is incomplete')
	}
	track := r.track()!
	return VodSpan{
		start: VodTime{r.pts_from, track.timescale}
		end:   VodTime{r.pts_end, track.timescale}
	}
}

// split_vod_overlap validates that both renditions have a shared presentation
// interval. The author must already have used a common clock epoch. Leading
// and trailing samples remain in their respective rendition spans.
pub fn split_vod_overlap(video SplitVodRendition, audio SplitVodRendition) !VodSpan {
	v := video.completed_span()!
	a := audio.completed_span()!
	video_track := video.track()!
	audio_track := audio.track()!
	if video_track.codec != .avc || audio_track.codec != .aac
		|| video.playlist.segments[0].discontinuity_sequence != audio.playlist.segments[0].discontinuity_sequence {
		return error('split VOD renditions have incompatible tracks or discontinuity sequences')
	}
	start := if vod_time_before(v.start, a.start) { a.start } else { v.start }
	end := if vod_time_before(a.end, v.end) { a.end } else { v.end }
	if !vod_time_before(start, end) {
		return error('split VOD renditions have no common presentation interval')
	}
	return VodSpan{start, end}
}
