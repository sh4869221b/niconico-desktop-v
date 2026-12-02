module media

import encoding.utf8
import math

const max_playlist = 1024 * 1024
const max_playlist_line = 8192
const max_playlist_entries = 4096

pub enum PlaylistKind {
	media
	master
}

pub struct Variant {
pub:
	uri         string
	bandwidth   u64
	codecs      string
	audio_group string
}

pub struct AudioRendition {
pub:
	group_id   string
	name       string
	uri        string
	is_default bool
}

pub struct Segment {
pub:
	uri                    string
	init_uri               string
	duration               f64
	sequence               u64
	discontinuity          bool
	discontinuity_sequence u64
}

pub struct Playlist {
pub:
	kind            PlaylistKind
	variants        []Variant
	audio           []AudioRendition
	segments        []Segment
	target_duration u64
	end_list        bool
}

fn uint_decimal(value string) !u64 {
	if value.len == 0 || value.len > 20 {
		return error('invalid HLS integer')
	}
	mut result := u64(0)
	for digit in value {
		if digit < `0` || digit > `9` || result > (u64(-1) - u64(digit - `0`)) / 10 {
			return error('invalid HLS integer')
		}
		result = result * 10 + u64(digit - `0`)
	}
	return result
}

fn hls_duration(line string) !f64 {
	if !line.contains(',') {
		return error('missing EXTINF duration separator')
	}
	value := line.all_before(',')
	parts := value.split('.')
	if parts.len > 2 {
		return error('invalid EXTINF duration')
	}
	uint_decimal(parts[0])!
	if parts.len == 2 {
		uint_decimal(parts[1])!
	}
	duration := value.f64()
	if duration <= 0 || math.is_inf(duration, 0) {
		return error('invalid EXTINF duration')
	}
	return duration
}

fn hls_uri(uri string) !string {
	for ch in uri {
		if ch <= 0x20 || ch == 0x7f {
			return error('invalid HLS URI')
		}
	}
	if uri.len == 0 {
		return error('missing HLS URI')
	}
	return uri
}

fn hls_attrs(input string) !map[string]string {
	mut attrs := map[string]string{}
	mut pos := 0
	for pos < input.len {
		start := pos
		for pos < input.len && ((input[pos] >= `A` && input[pos] <= `Z`)
			|| (input[pos] >= `0` && input[pos] <= `9`) || input[pos] == `-`) {
			pos++
		}
		if pos == start || pos == input.len || input[pos] != `=` {
			return error('invalid HLS attribute name')
		}
		name := input[start..pos]
		pos++
		quoted := pos < input.len && input[pos] == `"`
		if quoted {
			pos++
		}
		value_start := pos
		for pos < input.len && input[pos] != (if quoted {
			`"`
		} else {
			`,`
		}) {
			if input[pos] < 0x20 || (!quoted && (input[pos] == `"` || input[pos] == ` `)) {
				return error('invalid HLS attribute value')
			}
			pos++
		}
		if pos == value_start || (quoted && pos == input.len) || name in attrs {
			return error('invalid or duplicate HLS attribute')
		}
		attrs[name] = input[value_start..pos]
		if quoted {
			pos++
		}
		if pos == input.len {
			break
		}
		if input[pos] != `,` || pos + 1 == input.len {
			return error('invalid HLS attribute separator')
		}
		pos++
	}
	return attrs
}

// parse_playlist reads clear fMP4 HLS playlist text. The caller resolves each URI
// against the response URL and owns network access and authorization.
pub fn parse_playlist(input string) !Playlist {
	if input.len > max_playlist {
		return error('HLS playlist exceeds size limit')
	}
	if !utf8.validate_str(input) {
		return error('HLS playlist is not UTF-8')
	}
	lines := input.split('\n')
	if lines[0].trim_string_right('\r') != '#EXTM3U' {
		return error('missing HLS header')
	}
	mut variants := []Variant{}
	mut audio := []AudioRendition{}
	mut segments := []Segment{}
	mut pending_variant := map[string]string{}
	mut init_uri := ''
	mut duration := f64(0)
	mut sequence := u64(0)
	mut have_sequence := false
	mut target := u64(0)
	mut end_list := false
	mut discontinuity := false
	mut discontinuity_sequence := u64(0)
	mut have_discontinuity_sequence := false
	mut media_tags := false
	mut master_tags := false
	for raw in lines[1..] {
		line := raw.trim_string_right('\r')
		if line.len > max_playlist_line {
			return error('oversized HLS line')
		}
		for ch in line {
			if ch < 0x20 || ch == 0x7f {
				return error('control character in HLS line')
			}
		}
		if line == '' {
			continue
		}
		if !line.starts_with('#') {
			uri := hls_uri(line)!
			if pending_variant.len > 0 {
				bandwidth := uint_decimal(pending_variant['BANDWIDTH'])!
				if bandwidth == 0 || variants.len >= max_playlist_entries {
					return error('invalid HLS variant bandwidth or count')
				}
				variants << Variant{
					uri:         uri
					bandwidth:   bandwidth
					codecs:      pending_variant['CODECS']
					audio_group: pending_variant['AUDIO']
				}
				pending_variant.clear()
			} else {
				if duration == 0 || init_uri == '' || segments.len >= max_playlist_entries
					|| sequence > u64(-1) - u64(segments.len) {
					return error('missing HLS segment metadata or segment limit exceeded')
				}
				segments << Segment{
					uri:                    uri
					init_uri:               init_uri
					duration:               duration
					sequence:               sequence + u64(segments.len)
					discontinuity:          discontinuity
					discontinuity_sequence: discontinuity_sequence
				}
				duration = 0
				discontinuity = false
			}
			continue
		}
		if !line.starts_with('#EXT') {
			continue
		}
		if pending_variant.len > 0 {
			return error('missing URI after EXT-X-STREAM-INF')
		}
		tag := line.all_before(':')
		value := line.all_after(':')
		match tag {
			'#EXT-X-STREAM-INF' {
				master_tags = true
				pending_variant = hls_attrs(value)!
				if 'BANDWIDTH' !in pending_variant {
					return error('missing HLS variant bandwidth')
				}
			}
			'#EXT-X-MEDIA' {
				master_tags = true
				attrs := hls_attrs(value)!
				if attrs['TYPE'] != 'AUDIO' {
					continue
				}
				if audio.len >= max_playlist_entries || attrs['GROUP-ID'] == ''
					|| attrs['NAME'] == '' || attrs['DEFAULT'] !in ['', 'YES', 'NO'] {
					return error('invalid HLS audio rendition')
				}
				uri := if 'URI' in attrs { hls_uri(attrs['URI'])! } else { '' }
				audio << AudioRendition{
					group_id:   attrs['GROUP-ID']
					name:       attrs['NAME']
					uri:        uri
					is_default: attrs['DEFAULT'] == 'YES'
				}
			}
			'#EXTINF' {
				media_tags = true
				if duration != 0 {
					return error('unexpected HLS duration')
				}
				duration = hls_duration(value)!
			}
			'#EXT-X-MAP' {
				media_tags = true
				attrs := hls_attrs(value)!
				if 'BYTERANGE' in attrs {
					return error('HLS initialization byte ranges are unsupported')
				}
				init_uri = hls_uri(attrs['URI'])!
			}
			'#EXT-X-TARGETDURATION' {
				media_tags = true
				if target != 0 {
					return error('duplicate HLS target duration')
				}
				target = uint_decimal(value)!
				if target == 0 {
					return error('invalid HLS target duration')
				}
			}
			'#EXT-X-MEDIA-SEQUENCE' {
				media_tags = true
				if have_sequence || segments.len > 0 {
					return error('unexpected HLS media sequence')
				}
				sequence = uint_decimal(value)!
				have_sequence = true
			}
			'#EXT-X-DISCONTINUITY-SEQUENCE' {
				media_tags = true
				if have_discontinuity_sequence || segments.len > 0 || discontinuity {
					return error('unexpected HLS discontinuity sequence')
				}
				discontinuity_sequence = uint_decimal(value)!
				have_discontinuity_sequence = true
			}
			'#EXT-X-DISCONTINUITY' {
				media_tags = true
				if line != tag || discontinuity || discontinuity_sequence == u64(-1) {
					return error('invalid HLS discontinuity')
				}
				discontinuity = true
				discontinuity_sequence++
			}
			'#EXT-X-ENDLIST' {
				media_tags = true
				if end_list || line != tag {
					return error('unexpected HLS end tag')
				}
				end_list = true
			}
			'#EXT-X-KEY' {
				media_tags = true
				attrs := hls_attrs(value)!
				if attrs['METHOD'] != 'NONE' || attrs.len != 1 {
					return error('protected HLS segments are unsupported')
				}
			}
			'#EXT-X-SESSION-KEY' {
				return error('protected HLS sessions are unsupported')
			}
			'#EXT-X-BYTERANGE', '#EXT-X-PART', '#EXT-X-SKIP', '#EXT-X-GAP', '#EXT-X-DEFINE' {
				return error('unsupported HLS tag: ${tag}')
			}
			else {}
		}
	}
	if (master_tags && media_tags) || pending_variant.len != 0 || duration != 0 || discontinuity {
		return error('mixed or incomplete HLS playlist')
	}
	if master_tags && variants.len > 0 {
		mut audio_groups := map[string]bool{}
		for rendition in audio {
			audio_groups[rendition.group_id] = true
		}
		for variant in variants {
			if variant.audio_group != '' && variant.audio_group !in audio_groups {
				return error('HLS variant refers to an unknown audio group')
			}
		}
		return Playlist{
			kind:     .master
			variants: variants
			audio:    audio
		}
	}
	if !master_tags && target > 0 && segments.len > 0 {
		for segment in segments {
			if math.round(segment.duration) > f64(target) {
				return error('HLS segment exceeds target duration')
			}
		}
		return Playlist{
			segments:        segments
			target_duration: target
			end_list:        end_list
		}
	}
	return error('empty or invalid HLS playlist')
}
