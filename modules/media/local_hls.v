module media

// parse_local_split_vod_playlist validates the intentionally narrow local
// profile before the shared parser discards unsupported tags and attributes.
pub fn parse_local_split_vod_playlist(input string) !Playlist {
	if input.len > max_playlist {
		return error('HLS playlist exceeds size limit')
	}
	mut have_map := false
	mut ended := false
	for raw in input.split('\n')[1..] {
		line := raw.trim_string_right('\r')
		if line == '' || (line.starts_with('#') && !line.starts_with('#EXT')) {
			continue
		}
		if ended {
			return error('unexpected content after local HLS end tag')
		}
		if !line.starts_with('#EXT') {
			continue
		}
		tag := line.all_before(':')
		value := line.all_after(':')
		match tag {
			'#EXT-X-STREAM-INF' {
				local_hls_attrs(value, ['BANDWIDTH', 'AVERAGE-BANDWIDTH', 'CODECS', 'RESOLUTION',
					'FRAME-RATE', 'AUDIO'])!
			}
			'#EXT-X-MEDIA' {
				attrs := local_hls_attrs(value, ['TYPE', 'GROUP-ID', 'NAME', 'URI', 'DEFAULT',
					'AUTOSELECT', 'LANGUAGE', 'ASSOC-LANGUAGE', 'CHANNELS'])!
				if attrs['TYPE'] != 'AUDIO' || attrs['URI'] == '' {
					return error('local HLS requires a separate audio rendition')
				}
			}
			'#EXT-X-MAP' {
				local_hls_attrs(value, ['URI'])!
				if have_map {
					return error('local HLS supports only one initialization map per playlist')
				}
				have_map = true
			}
			'#EXT-X-KEY' {
				if value != 'METHOD=NONE' {
					return error('protected HLS is unsupported')
				}
			}
			'#EXT-X-PLAYLIST-TYPE' {
				if value != 'VOD' {
					return error('local HLS supports finite VOD only')
				}
			}
			'#EXT-X-VERSION' {
				if uint_decimal(value)! < 6 {
					return error('local HLS requires fMP4 playlist version 6 or later')
				}
			}
			'#EXT-X-INDEPENDENT-SEGMENTS' {
				if line != tag {
					return error('invalid local HLS independent-segments tag')
				}
			}
			'#EXT-X-ENDLIST' {
				ended = true
			}
			'#EXTINF', '#EXT-X-TARGETDURATION', '#EXT-X-MEDIA-SEQUENCE' {}
			else {
				return error('unsupported local HLS tag')
			}
		}
	}
	return parse_split_vod_playlist(input)
}

fn local_hls_attrs(value string, allowed []string) !map[string]string {
	attrs := hls_attrs(value)!
	for name in attrs.keys() {
		if name !in allowed {
			return error('unsupported local HLS attribute')
		}
	}
	return attrs
}
