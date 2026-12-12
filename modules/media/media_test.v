module media

import encoding.binary

// Make the fixture bytes independent of the source checkout's line endings.
const master_fixture = '#EXTM3U\n' +
	'#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Mono",DEFAULT=YES,URI="audio.m3u8"\n' +
	'#EXT-X-STREAM-INF:BANDWIDTH=123456,CODECS="avc1.42000a,mp4a.40.2",AUDIO="audio"\n' +
	'video.m3u8\n'

const media_fixture = '#EXTM3U\n' +
	'#EXT-X-VERSION:7\n' +
	'#EXT-X-TARGETDURATION:1\n' +
	'#EXT-X-MEDIA-SEQUENCE:42\n' +
	'#EXT-X-DISCONTINUITY-SEQUENCE:11\n' +
	'#EXT-X-MAP:URI="init.mp4"\n' +
	'#EXTINF:0.021333,\n' +
	'first.m4s\n' +
	'#EXT-X-DISCONTINUITY\n' +
	'#EXT-X-MAP:URI="new-init.mp4"\n' +
	'#EXTINF:0.021333,\n' +
	'second.m4s\n' +
	'#EXT-X-ENDLIST\n'

fn word(value u32) []u8 {
	mut result := []u8{len: 4}
	binary.big_endian_put_u32(mut result, value)
	return result
}

fn fixture_box(kind string, parts ...[]u8) []u8 {
	mut length := 8
	for part in parts {
		length += part.len
	}
	mut result := word(u32(length))
	result << kind.bytes()
	for part in parts {
		result << part
	}
	return result
}

fn fixture_track(id u32, timescale u32, video bool, config []u8) []u8 {
	entry_name, entry_size, config_name, handler := if video {
		'avc1', 78, 'avcC', 'vide'
	} else {
		'mp4a', 28, 'esds', 'soun'
	}
	mut entry := []u8{len: entry_size}
	entry[7] = 1
	entry_box := fixture_box(entry_name, entry, fixture_box(config_name, config))
	sample_table := fixture_box('stbl', fixture_box('stsd', word(0), word(1), entry_box))
	data_ref := fixture_box('dref', word(0), word(1), fixture_box('url ', word(1)))
	media_info := fixture_box('minf', fixture_box('dinf', data_ref), sample_table)
	media_box := fixture_box('mdia', fixture_box('mdhd', word(0), word(0), word(0), word(timescale),
		word(0), word(0)), fixture_box('hdlr', word(0), word(0), handler.bytes(), []u8{len: 12}),
		media_info)
	return fixture_box('trak', fixture_box('tkhd', word(3), word(0), word(0), word(id),
		[]u8{len: 68}), media_box)
}

fn fixture_avcc() []u8 {
	return [u8(1), 66, 0, 10, 255, 225, 0, 6, 0x67, 0x42, 0, 0x0a, 0xda, 0x79, 1, 0, 4, 0x68, 0xce,
		0x3c, 0x80]
}

fn fixture_esds() []u8 {
	return [
		u8(0),
		0,
		0,
		0,
		3,
		25,
		0,
		1,
		0,
		4,
		17,
		0x40,
		0x15,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		5,
		2,
		0x11,
		0x88,
		6,
		1,
		2,
	]
}

fn fixture_init() []u8 {
	video := fixture_track(1, 90000, true, fixture_avcc())
	audio := fixture_track(2, 48000, false, fixture_esds())
	mvex := fixture_box('mvex', fixture_box('trex', word(0), word(1), word(1), word(1920),
		word(0), word(0)), fixture_box('trex', word(0), word(2), word(1), word(1024),
		word(4), word(0)))
	mut data := fixture_box('ftyp', 'iso6'.bytes(), word(0), 'iso6'.bytes())
	data << fixture_box('moov', fixture_box('mvhd', []u8{len: 12}, word(1000), []u8{len: 84}),
		video, audio, mvex)
	return data
}

// Opaque compressed bytes; the container parser does not interpret their contents.
fn fixture_avc_sample() []u8 {
	return [u8(0), 0, 0, 2, 0x65, 0x80]
}

fn fixture_aac_sample() []u8 {
	return [u8(0x21), 0x10, 0x04, 0]
}

fn fixture_moof(video_offset int, audio_offset int, video_size int, audio_count u32) []u8 {
	video := fixture_box('traf', fixture_box('tfhd', word(0x020000), word(1)), fixture_box('tfdt',
		word(0x01000000), word(0), word(100)), fixture_box('trun', word(0x01000a01), word(1),
		word(u32(video_offset)), word(u32(video_size)), word(u32(-120))))
	audio := fixture_box('traf', fixture_box('tfhd', word(0x020000), word(2)), fixture_box('tfdt',
		word(0), word(200)), fixture_box('trun', word(1), word(audio_count), word(u32(audio_offset))),
		fixture_box('trun', word(0), word(1)))
	return fixture_box('moof', fixture_box('mfhd', word(0), word(1)), video, audio)
}

fn fixture_fragment(video_offset_delta int, audio_offset_delta int, size_delta int, count u32) []u8 {
	video := fixture_avc_sample()
	audio := fixture_aac_sample()
	offset := fixture_moof(0, 0, 0, 0).len + 8
	mut result := fixture_box('styp', 'msdh'.bytes(), word(0))
	result << fixture_moof(offset + video_offset_delta, offset + video.len + audio_offset_delta,
		video.len + size_delta, count)
	result << fixture_box('mdat', video, audio, audio)
	return result
}

fn samples_from_temporary_fragment(init InitSegment) ![]Sample {
	fragment := fixture_fragment(0, 0, 0, 1)
	return demux_fragment(init, fragment)
}

fn test_mp4_samples_keep_payloads_after_fragment_goes_out_of_scope() ! {
	init := parse_init(fixture_init())!
	mut retained := [][]Sample{cap: 64}
	for _ in 0 .. 64 {
		retained << samples_from_temporary_fragment(init)!
	}
	gc_collect()
	video := fixture_avc_sample()
	audio := fixture_aac_sample()
	for samples in retained {
		assert samples.len == 3
		assert samples[0].data == video
		assert samples[1].data == audio
		assert samples[2].data == audio
	}
}

fn test_mp4_samples_keep_payloads_when_input_is_reused() ! {
	init := parse_init(fixture_init())!
	mut fragment := fixture_fragment(0, 0, 0, 1)
	samples := demux_fragment(init, fragment)!
	for i in 0 .. fragment.len {
		fragment[i] = 0
	}
	assert samples.len == 3
	assert samples[0].data == fixture_avc_sample()
	assert samples[1].data == fixture_aac_sample()
	assert samples[2].data == fixture_aac_sample()
}

fn test_synthetic_hls_fmp4_demux() ! {
	master := parse_playlist(master_fixture)!
	assert master.kind == .master
	assert master.variants.len == 1
	assert master.variants[0].uri == 'video.m3u8'
	assert master.variants[0].codecs == 'avc1.42000a,mp4a.40.2'
	assert master.variants[0].audio_group == master.audio[0].group_id
	assert master.audio[0].uri == 'audio.m3u8'
	assert master.audio[0].is_default

	playlist := parse_playlist(media_fixture.replace('\n', '\r\n'))!
	assert playlist.kind == .media
	assert playlist.end_list
	assert playlist.target_duration == 1
	assert playlist.segments[0].init_uri == 'init.mp4'
	assert playlist.segments[0].uri == 'first.m4s'
	assert playlist.segments[0].sequence == 42
	assert !playlist.segments[0].discontinuity
	assert playlist.segments[0].discontinuity_sequence == 11
	assert playlist.segments[1].init_uri == 'new-init.mp4'
	assert playlist.segments[1].sequence == 43
	assert playlist.segments[1].discontinuity
	assert playlist.segments[1].discontinuity_sequence == 12

	// A source supplies the bytes associated with the HLS references.
	resources := {
		'init.mp4':  fixture_init()
		'first.m4s': fixture_fragment(0, 0, 0, 1)
	}
	init := parse_init(resources[playlist.segments[0].init_uri])!
	samples := demux_fragment(init, resources[playlist.segments[0].uri])!
	assert init.tracks.len == 2
	assert samples.len == 3
	assert samples[0].track_id == 1
	assert samples[0].dts == 100
	assert samples[0].pts == -20
	assert samples[0].duration == 1920
	assert samples[0].sync
	assert samples[0].data == fixture_avc_sample()

	for offset in 0 .. 2 {
		sample := samples[offset + 1]
		assert sample.track_id == 2
		assert sample.dts == 200 + offset * 1024
		assert sample.pts == sample.dts
		assert sample.data == fixture_aac_sample()
	}
}

fn test_hls_rejects_unsupported_and_boundary_inputs() {
	for input in [
		'',
		'EXTM3U',
		'#EXTM3U\r\r\n',
		'#EXTM3U\n' + [u8(0xff)].bytestr(),
		media_fixture.replace('#EXTINF:0.021333,', '#EXTINF:NaN,'),
		media_fixture.replace('#EXT-X-TARGETDURATION:1', '#EXT-X-TARGETDURATION:0'),
		media_fixture.replace('42', '18446744073709551615'),
		media_fixture.replace('42', '18446744073709551616'),
		media_fixture.replace('URI="init.mp4"', 'URI="init.mp4",BYTERANGE="10@0"'),
		media_fixture.replace('#EXTINF:0.021333,', '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="key"\n#EXTINF:0.021333,'),
		media_fixture.replace('first.m4s', 'invalid uri\nfirst.m4s'),
		master_fixture.replace('AUDIO="audio"', 'AUDIO="missing"'),
		master_fixture.replace('BANDWIDTH=123456', 'BANDWIDTH=1,BANDWIDTH=2'),
		master_fixture + '#EXT-X-ENDLIST\n',
		'#EXTM3U\n' + 'a'.repeat(max_playlist),
	] {
		if _ := parse_playlist(input) {
			assert false
		}
	}
}

fn test_mp4_rejects_truncation_ranges_and_sample_budget() ! {
	init_bytes := fixture_init()
	for n in 0 .. init_bytes.len {
		if _ := parse_init(init_bytes[..n]) {
			assert false
		}
	}
	init := parse_init(init_bytes)!
	fragment := fixture_fragment(0, 0, 0, 1)
	for n in 0 .. fragment.len {
		if _ := demux_fragment(init, fragment[..n]) {
			assert false
		}
	}
	for bad in [
		fixture_fragment(-8, 0, 0, 1),
		fixture_fragment(0, -1, 0, 1),
		fixture_fragment(0, 0, 9, 1),
		fixture_fragment(0, 0, 0, u32(max_samples + 1)),
		fixture_box('pssh', word(0)),
	] {
		if _ := demux_fragment(init, bad) {
			assert false
		}
	}
}

fn test_mp4_decode_time_versions_and_edit_list_limit() ! {
	v0 := fixture_box('tfdt', word(0), word(0xffff_ffff))
	v1 := fixture_box('tfdt', word(0x0100_0000), word(1), word(0))
	last_u32 := base_decode_time(v0, boxes(v0, 0, v0.len)![0])!
	next_u64 := base_decode_time(v1, boxes(v1, 0, v1.len)![0])!
	assert last_u32 == i64(0xffff_ffff) && next_u64 == last_u32 + 1

	edit := fixture_box('edts', fixture_box('elst', word(0), word(0)))
	track := fixture_box('trak', edit)
	if _ := read_track(track, boxes(track, 0, track.len)![0]) {
		assert false, 'accepted an MP4 edit list'
	} else {
		assert err.msg() == 'unsupported MP4 box: edts'
	}
}
