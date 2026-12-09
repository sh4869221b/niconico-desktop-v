module media

const split_master_fixture = '#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="Tone",URI="sound.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="other",NAME="Tone",URI="other.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=1000000,AUDIO="aac"
picture.m3u8
'

const split_media_fixture = '#EXTM3U
#EXT-X-TARGETDURATION:1
#EXT-X-MAP:URI="init.mp4"
#EXTINF:1.0,
first.m4s
#EXTINF:1.0,
second.m4s
#EXT-X-ENDLIST
'

fn test_split_vod_selects_only_the_named_audio_in_the_variant_group() ! {
	master := parse_split_vod_playlist(split_master_fixture)!
	selected := select_split_vod(master, 0, 'Tone')!
	assert selected.video_uri == 'picture.m3u8'
	assert selected.audio_uri == 'sound.m3u8'
	if _ := select_split_vod(master, 0, 'Missing') {
		assert false
	}
	duplicate := split_master_fixture.replace('GROUP-ID="other"', 'GROUP-ID="aac"')
	if _ := select_split_vod(parse_split_vod_playlist(duplicate)!, 0, 'Tone') {
		assert false
	}
	in_band := split_master_fixture.replace(',URI="sound.m3u8"', '')
	if _ := select_split_vod(parse_split_vod_playlist(in_band)!, 0, 'Tone') {
		assert false
	}
}

fn test_split_vod_requires_a_finite_continuous_single_map_rendition() ! {
	playlist := parse_split_vod_playlist(split_media_fixture)!
	assert split_vod_init_uri(playlist)! == 'init.mp4'
	for extra in ['#EXT-X-DISCONTINUITY', '#EXT-X-MAP:URI="other.mp4"'] {
		text := split_media_fixture.replace('first.m4s', 'first.m4s\n${extra}')
		assert text != split_media_fixture
		if _ := split_vod_init_uri(parse_split_vod_playlist(text)!) {
			assert false
		}
	}
	text := split_media_fixture.replace('#EXT-X-ENDLIST', '')
	if _ := split_vod_init_uri(parse_split_vod_playlist(text)!) {
		assert false
	}
	if _ := parse_split_vod_playlist('${split_media_fixture}#EXT-X-I-FRAMES-ONLY\n') {
		assert false
	}
}

fn test_vod_clock_compares_native_timescales_without_rounding_or_overflow() {
	video := VodTime{74, 30}
	audio := VodTime{118400, 48000}
	assert !vod_time_before(video, audio) && !vod_time_before(audio, video)
	assert vod_time_before(VodTime{-1, 30}, VodTime{-1, 48000})
	assert vod_time_before(VodTime{-1, 48000}, VodTime{0, 30})
	assert vod_time_before(VodTime{max_timestamp - 1, 4294967295}, VodTime{max_timestamp, 4294967295})
	assert vod_time_before(VodTime{-max_timestamp - 1, 1}, VodTime{-max_timestamp, 1})
	assert vod_time_before(VodTime{4294967293, 4294967294}, VodTime{4294967294, 4294967295})
}

fn test_uninitialized_vod_cursor_returns_no_segment() {
	mut cursor := SplitVodRendition{}
	if _ := cursor.next_segment() {
		assert false
	}
	if _ := cursor.track() {
		assert false
	}
	if _ := cursor.demux_next([]u8{}) {
		assert false
	}
}

fn test_split_vod_rejects_incomplete_and_endpoint_only_overlap() ! {
	playlist := parse_split_vod_playlist(split_media_fixture)!
	video := SplitVodRendition{
		playlist: playlist
		init:     InitSegment{
			tracks: [Track{ codec: .avc, timescale: 30 }]
		}
		index:    2
		pts_from: 30
		pts_end:  60
	}
	mut audio := SplitVodRendition{
		playlist: playlist
		init:     InitSegment{
			tracks: [Track{ codec: .aac, timescale: 48000 }]
		}
		index:    1
		pts_from: 96000
		pts_end:  144000
	}
	if _ := split_vod_overlap(video, audio) {
		assert false
	}
	audio.index = 2
	if _ := split_vod_overlap(video, audio) {
		assert false
	}
	audio.pts_from--
	span := split_vod_overlap(video, audio)!
	assert span.start == VodTime{95999, 48000}
	assert span.end == VodTime{60, 30}
}
