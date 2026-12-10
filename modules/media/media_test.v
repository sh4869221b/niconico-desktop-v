module media

import crypto.sha256
import encoding.binary
import math
import os
import rand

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

fn fixture_yuv() []u8 {
	mut data := []u8{cap: 384}
	for i in 0 .. 256 {
		data << u8(if i in [1, 2] { i - 1 } else { i })
	}
	data << []u8{len: 64, init: 0x40}
	data << []u8{len: 64, init: 0xc0}
	return data
}

fn fixture_idr_nal(rbsp []u8) []u8 {
	mut nal := [u8(0x65)]
	mut zeros := 0
	for byte in rbsp {
		if zeros == 2 && byte <= 3 {
			nal << u8(3)
			zeros = 0
		}
		nal << byte
		zeros = if byte == 0 { zeros + 1 } else { 0 }
	}
	return nal
}

fn fixture_avc_sample() []u8 {
	mut rbsp := [u8(0xb8), 0x4a, 0x0d, 0x00]
	rbsp << fixture_yuv()
	rbsp << u8(0x80)
	nal := fixture_idr_nal(rbsp)
	mut sample := word(u32(nal.len))
	sample << nal
	return sample
}

fn fixture_aac_sample() []u8 {
	return [u8(0x00), 0xc8, 0x00, 0x07]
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

fn test_synthetic_hls_fmp4_to_yuv_and_pcm() ! {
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
	frame := decode_avc(init.tracks[0], samples[0])!
	assert frame.width == 16
	assert frame.height == 16
	assert frame.pts == -20
	assert frame.timescale == 90000
	mut yuv := frame.y.clone()
	yuv << frame.cb
	yuv << frame.cr
	assert yuv == fixture_yuv()
	assert sha256.hexhash(yuv.bytestr()) == '4cdc12d6bf6d2996d2f3b30d12a52e385c763950be35a39ae8cb0b82aff61667'

	for offset in 0 .. 2 {
		sample := samples[offset + 1]
		assert sample.track_id == 2
		assert sample.dts == 200 + offset * 1024
		assert sample.pts == sample.dts
		decoded := decode_aac(init.tracks[1], sample)!
		assert decoded.sample_rate == 48000
		assert decoded.channels == 1
		assert decoded.pts == sample.pts
		assert decoded.timescale == 48000
		assert decoded.pcm == []i16{len: 1024}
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
	if _ := read_track(track, boxes(track, 0, track.len)![0], 1000, false) {
		assert false, 'accepted an MP4 edit list'
	} else {
		assert err.msg() == 'unsupported MP4 box: edts'
	}
}

fn test_avc_rejects_changed_trailing_bits_and_bad_emulation() ! {
	init := parse_init(fixture_init())!
	mut bytes := fixture_avc_sample()
	bytes[bytes.len - 1] = 0
	for sample in [
		Sample{
			track_id:  1
			timescale: 90000
			data:      bytes
			sync:      true
		},
		Sample{
			track_id:  1
			timescale: 90000
			data:      fixture_avc_sample()
			sync:      false
		},
		Sample{
			track_id:  1
			timescale: 90000
			data:      [u8(0), 0, 0, 4, 0x65, 0, 0, 1]
			sync:      true
		},
	] {
		if _ := decode_avc(init.tracks[0], sample) {
			assert false
		}
	}
}

fn test_aac_rejects_invalid_band_count_and_extra_elements() ! {
	init := parse_init(fixture_init())!
	for bytes in [[u8(0), 0xc8, 0x1f, 0x87], [u8(0), 0xc8, 0, 0],
		[u8(0), 0xc8, 0]] {
		if _ := decode_aac(init.tracks[1], Sample{ track_id: 2, timescale: 48000, data: bytes }) {
			assert false
		}
	}
}

fn reference_command(command string) ! {
	result := os.execute(command)
	if result.exit_code != 0 {
		return error('reference FFmpeg failed: ${result.output}')
	}
}

fn test_reference_hls_remux() ! {
	$if media_reference ? {
		dir := os.join_path(os.temp_dir(), 'nico-media-' + rand.uuid_v4())
		os.mkdir(dir)!
		defer {
			os.rmdir_all(dir) or { panic(err) }
		}
		h264 := os.join_path(dir, 'input.h264')
		aac := os.join_path(dir, 'input.aac')
		yuv_path := os.join_path(dir, 'oracle.yuv')
		pcm_path := os.join_path(dir, 'oracle.pcm')
		playlist_path := os.join_path(dir, 'playlist.m3u8')
		mut annex_b := [u8(0), 0, 0, 1, 0x67, 0x42, 0, 0x0a, 0xda, 0x79, 0, 0, 1, 0x68, 0xce, 0x3c,
			0x80, 0, 0, 1]
		annex_b << fixture_avc_sample()[4..]
		os.write_file_array(h264, annex_b)!
		mut adts := [u8(0xff), 0xf1, 0x4c, 0x40, 0x01, 0x7f, 0xfc]
		adts << fixture_aac_sample()
		os.write_file_array(aac, adts)!
		ffmpeg := 'ffmpeg -nostdin -hide_banner -loglevel error'
		reference_command('${ffmpeg} -f h264 -i ${os.quoted_path(h264)} -frames:v 1 -pix_fmt yuv420p -f rawvideo ${os.quoted_path(yuv_path)}')!
		reference_command('${ffmpeg} -f aac -i ${os.quoted_path(aac)} -frames:a 1 -f s16le ${os.quoted_path(pcm_path)}')!
		reference_command('${ffmpeg} -framerate 1 -i ${os.quoted_path(h264)} -i ${os.quoted_path(aac)} -c copy -bsf:v "filter_units=remove_types=7|8" -bsf:a aac_adtstoasc -f hls -hls_segment_type fmp4 -hls_segment_options use_editlist=0 -hls_list_size 0 ${os.quoted_path(playlist_path)}')!
		playlist := parse_playlist(os.read_file(playlist_path)!)!
		assert playlist.segments.len == 1
		segment := playlist.segments[0]
		assert segment.init_uri == 'init.mp4'
		assert segment.uri == 'playlist0.m4s'
		init := parse_init(os.read_bytes(os.join_path(dir, segment.init_uri))!)!
		samples := demux_fragment(init, os.read_bytes(os.join_path(dir, segment.uri))!)!
		assert init.tracks.len == 2
		assert samples.len == 2
		assert samples[0].pts == 0
		assert samples[0].dts == 0
		assert samples[0].duration == samples[0].timescale
		assert samples[1].pts == 0
		assert samples[1].dts == 0
		assert samples[1].duration == 1024
		video := decode_avc(init.tracks[0], samples[0])!
		mut yuv := video.y.clone()
		yuv << video.cb
		yuv << video.cr
		assert yuv == os.read_bytes(yuv_path)!
		audio := decode_aac(init.tracks[1], samples[1])!
		mut pcm := []u8{cap: audio.pcm.len * 2}
		for value in audio.pcm {
			pcm << u8(value & 0xff)
			pcm << u8(u16(value) >> 8)
		}
		assert pcm == os.read_bytes(pcm_path)!
	}
}

fn test_avc_places_four_pcm_macroblocks_into_their_planes() ! {
	// Extend the 16×16 SPS to a 2×2 macroblock grid.
	avcc := [u8(1), 66, 0, 10, 255, 225, 0, 7, 0x67, 0x42, 0, 0x0a, 0xda, 0x25, 0x90, 1, 0, 4,
		0x68, 0xce, 0x3c, 0x80]
	mut rbsp := [u8(0xb8), 0x4a]
	for mb in 0 .. 4 {
		rbsp << [u8(0x0d), 0]
		rbsp << []u8{len: 256, init: u8(mb + 16)}
		rbsp << []u8{len: 64, init: u8(mb + 32)}
		rbsp << []u8{len: 64, init: u8(mb + 64)}
	}
	rbsp << u8(0x80)
	nal := fixture_idr_nal(rbsp)
	mut data := word(u32(nal.len))
	data << nal
	frame := decode_avc(Track{ id: 1, timescale: 90000, config: avcc }, Sample{
		track_id:  1
		timescale: 90000
		data:      data
		sync:      true
	})!
	assert frame.width == 32
	assert frame.height == 32
	for row in 0 .. 32 {
		for col in 0 .. 32 {
			assert frame.y[row * 32 + col] == u8(16 + row / 16 * 2 + col / 16)
		}
	}
	for row in 0 .. 16 {
		for col in 0 .. 16 {
			assert frame.cb[row * 16 + col] == u8(32 + row / 8 * 2 + col / 8)
			assert frame.cr[row * 16 + col] == u8(64 + row / 8 * 2 + col / 8)
		}
	}
}

fn aac_test_track(frequency_index u32, channels u32) Track {
	mut config := fixture_esds()
	config[26] = u8(0x10 | (frequency_index >> 1))
	config[27] = u8((frequency_index << 7) | (channels << 3))
	return Track{
		id:        2
		timescale: u32(aac_sample_rates[frequency_index])
		codec:     .aac
		config:    config
	}
}

fn aac_test_sample(track Track, data []u8, index int) Sample {
	return Sample{
		track_id:  track.id
		data:      data
		pts:       i64(index) * 1024
		duration:  1024
		timescale: track.timescale
	}
}

fn aac_test_units() [][]u8 {
	// A: sf=180, sfb 0 = [2, 0, 0, 0].
	// B: sf=181, zero section, sf=180, sf=181. The respective bands are
	// [0,-1,1,-1], [0,0,0,0], [-2,1,0,2] and [1,-2,-2,2].
	return [[u8(0x01), 0x68, 0x00, 0x9c, 0x21, 0xb1, 0xc0],
		[u8(0x01), 0x68, 0x02, 0x1c, 0x20, 0x17, 0x15, 0x4a, 0x17, 0x8e, 0x96, 0xed, 0x5e, 0x57],
		fixture_aac_sample(), fixture_aac_sample()]
}

fn test_aac_decodes_nonzero_spectrum_and_overlaps_continuous_frames() ! {
	units := aac_test_units()
	// Selected samples from FFmpeg 7.1.5, in PCM units. These checkpoints
	// cover the IQ amplitude (q=2), scale deltas, sign bits and overlap.
	indices := [0, 128, 256, 511, 512, 768, 1023]
	expected := [[1, 280, 378, 1, -1, -914, -1823], [-1821, -936, -1955, -1921, -1728, -1245, -5863],
		[-5706, -8908, 2189, 1447, 1445, 984, -4], [0, 0, 0, 0, 0, 0, 0]]
	for frequency_index in [u32(3), 4] {
		track := aac_test_track(frequency_index, 1)
		mut decoder := new_aac_decoder(track)!
		for index, data in units {
			sample := aac_test_sample(track, data, index)
			frame := decoder.decode(sample)!
			assert frame.pcm.len == 1024
			assert frame.channels == 1
			assert frame.sample_rate == aac_sample_rates[frequency_index]
			assert frame.pts == sample.pts
			assert frame.timescale == sample.timescale
			for check, offset in indices {
				assert math.abs(int(frame.pcm[offset]) - expected[index][check]) <= 1
			}
			if index == 3 {
				assert frame.pcm.all(it == 0)
			}
		}
		first := aac_test_sample(track, units[0], 0)
		standalone := decode_aac(track, first)!
		decoder.decode(first)!
		decoder.reset()
		assert decoder.decode(first)!.pcm == standalone.pcm
	}
}

fn aac_test_bits(bits string) []u8 {
	mut data := []u8{len: (bits.len + 7) / 8}
	for index, bit in bits {
		assert bit == `0` || bit == `1`
		data[index / 8] |= (bit - `0`) << (7 - index % 8)
	}
	return data
}

fn test_aac_clamps_pcm_without_wrapping() ! {
	// Gain 255, one long-window HCB7 band, then (1,0) and (0,0).
	header := '0000000' + '11111111' + '0000' + '000001' + '0'
	data := aac_test_bits(header + '011100001' + '0' + '000' + '10000' + '111')
	track := aac_test_track(3, 1)
	frame := decode_aac(track, aac_test_sample(track, data, 0))!
	assert frame.pcm[128] == 32767
	assert frame.pcm[768] == -32768
}

fn test_aac_rejects_invalid_units_without_changing_overlap() ! {
	units := aac_test_units()
	track := aac_test_track(3, 1)
	mut decoder := new_aac_decoder(track)!
	decoder.decode(aac_test_sample(track, units[0], 0))!
	for end in 0 .. units[1].len {
		if _ := decoder.decode(aac_test_sample(track, units[1][..end], 1)) {
			assert false, 'accepted truncated access unit of ${end} bytes'
		}
	}
	// Gain 180, sine long window, one SFB, no predictor.
	ics := '0000' + '000001' + '0'
	header := '0000000' + '10110100' + ics
	// HCB7, one band, scale delta zero, then no coding-tool flags.
	spectral := header + '0111000010000'
	mut extra := units[0].clone()
	extra << u8(0)
	mut padding := units[0].clone()
	padding[padding.len - 1] |= 1
	mut predicted := units[0].clone()
	predicted[3] |= 0x40
	truncated_fill := aac_test_bits('110' + '0111' + '0000' + '000000000000000000000')
	sbr_fill := aac_test_bits('110' + '0001' + '1101' + '000000000000000000000')
	for data in [extra, padding, predicted, truncated_fill, sbr_fill, []u8{len:
		max_aac_access_unit + 1},
	// Invalid section lengths, reserved/intensity codebooks and truncated PNS.
		aac_test_bits(header + '011100000'), aac_test_bits(header + '011100010'),
		aac_test_bits(header + '011111111'), aac_test_bits(header + '110000001'),
		aac_test_bits(header + '110100001'), aac_test_bits(header + '111100001'),
		// Pulse, TNS and gain control, plus an unexpected element after spectrum.
		aac_test_bits(header + '0111000010100'), aac_test_bits(header + '0111000010010'),
		aac_test_bits(header + '0111000010001'), aac_test_bits(spectral + '00110')] {
		if _ := decoder.decode(aac_test_sample(track, data, 1)) {
			assert false, 'accepted unsupported or malformed bytes ${data}'
		}
	}
	overflow_deltas := {
		'11111111': '1010'
		'00000000': '100'
	}
	for gain, delta in overflow_deltas {
		data := aac_test_bits('0000000' + gain + ics + '011100001' + delta + '000' + '00' + '111')
		if _ := decoder.decode(aac_test_sample(track, data, 1)) {
			assert false, 'accepted an out-of-range scalefactor'
		} else {
			assert err.msg() == 'AAC scalefactor is out of range'
		}
	}
	// The next valid zero-spectrum unit still receives the first frame's tail.
	frame := decoder.decode(aac_test_sample(track, units[2], 1))!
	assert frame.pcm[256] == -2202
	assert decoder.decode(aac_test_sample(track, units[3], 2))!.pcm.all(it == 0)
}

fn test_aac_coded_bands_require_a_supported_rate() ! {
	units := aac_test_units()
	track_32k := aac_test_track(5, 1)
	if _ := decode_aac(track_32k, aac_test_sample(track_32k, units[0], 0)) {
		assert false
	}
	assert decode_aac(track_32k, aac_test_sample(track_32k, units[2], 0))!.pcm.all(it == 0)
}

fn test_aac_applies_previous_window_shape() ! {
	units := aac_test_units()
	track := aac_test_track(3, 1)
	mut decoder := new_aac_decoder(track)!
	kbd_silence := [u8(0), 0xc8, 0x20, 0x07]
	assert decoder.decode(aac_test_sample(track, kbd_silence, 0))!.pcm.all(it == 0)
	kbd_left := decoder.decode(aac_test_sample(track, units[0], 1))!
	decoder.reset()
	sine_left := decoder.decode(aac_test_sample(track, units[0], 0))!
	assert kbd_left.pcm.any(it != 0)
	assert sine_left.pcm.any(it != 0)
	assert kbd_left.pcm != sine_left.pcm
}

fn test_aac_escape_magnitudes_are_bounded() ! {
	mut minimum := Bits{
		data: aac_test_bits('00000')
	}
	assert aac_escape_magnitude(mut minimum)! == 16
	mut maximum := Bits{
		data: aac_test_bits('111111110' + '111111111111')
	}
	assert aac_escape_magnitude(mut maximum)! == 8191
	mut too_large := Bits{
		data: aac_test_bits('111111111')
	}
	if _ := aac_escape_magnitude(mut too_large) {
		assert false
	}
}

fn test_aac_sync_extension_must_signal_sbr_absent() ! {
	base := fixture_esds()
	mut extended := base[..28].clone()
	extended[5] += 3 // ES descriptor size
	extended[10] += 3 // DecoderConfigDescriptor size
	extended[25] += 3 // AudioSpecificConfig size
	extended << [u8(0x56), 0xe5, 0]
	extended << base[28..]
	assert aac_config(extended)!.rate == 48000
	extended[30] |= 0x80 // sbrPresentFlag
	if _ := aac_config(extended) {
		assert false
	}
}

fn test_aac_nonzero_ffmpeg_reference() ! {
	$if media_reference ? {
		dir := os.join_path(os.temp_dir(), 'nico-aac-' + rand.uuid_v4())
		os.mkdir(dir)!
		defer {
			os.rmdir_all(dir) or { panic(err) }
		}
		units := aac_test_units()
		for frequency_index in [u32(3), 4] {
			track := aac_test_track(frequency_index, 1)
			input := os.join_path(dir, 'input-${frequency_index}.aac')
			output := os.join_path(dir, 'reference-${frequency_index}.s16le')
			os.write_file_array(input, aac_test_adts(units, frequency_index, 1))!
			reference_command('ffmpeg -nostdin -hide_banner -loglevel error -xerror -err_detect explode -c:a aac -f aac -i ${os.quoted_path(input)} -c:a pcm_s16le -f s16le ${os.quoted_path(output)}')!
			pcm := os.read_bytes(output)!
			assert pcm.len == units.len * 1024 * 2
			mut decoder := new_aac_decoder(track)!
			mut max_error := 0
			for index, data in units {
				frame := decoder.decode(aac_test_sample(track, data, index))!
				assert frame.pcm.len == 1024
				for offset, value in frame.pcm {
					byte_index := (index * 1024 + offset) * 2
					reference := i16(u16(pcm[byte_index]) | (u16(pcm[byte_index + 1]) << 8))
					max_error = math.max(max_error, math.abs(int(value) - int(reference)))
				}
			}
			println('${track.timescale} Hz mono AAC, ${pcm.len / 2} samples, max absolute error ${max_error} LSB')
			assert max_error <= 1
		}
	}
}

fn test_aac_encoder_output_matches_ffmpeg_through_fragmented_mp4() ! {
	$if media_reference ? {
		dir := os.join_path(os.temp_dir(), 'nico-aac-encoder-' + rand.uuid_v4())
		os.mkdir(dir)!
		defer {
			os.rmdir_all(dir) or { panic(err) }
		}
		for rate in [44100, 48000] {
			tone := '0.14*sin(2*PI*440*t)+0.045*sin(2*PI*990*t)'
			fixture := aac_encoder_reference(dir, 'mono-${rate}', tone, rate, 1)!
			track, samples, reference := fixture.track, fixture.samples, fixture.pcm
			assert samples.len == if rate == 44100 {
				9
			} else {
				10
			}
			assert reference.len == samples.len * aac_frame_samples * 2
			mut decoder := new_aac_decoder(track)!
			mut max_error := 0
			mut square_error := f64(0)
			mut peak := 0
			mut windows := map[AacWindowSequence]bool{}
			mut kbd_seen := false
			for index, sample in samples {
				// Verify which filterbank paths the independently produced
				// fixture actually covers.
				spectrum := aac_access_unit(sample.data, decoder.config)!.spectra[0]
				windows[spectrum.sequence] = true
				kbd_seen = kbd_seen || spectrum.kbd
				frame := decoder.decode(sample)!
				assert frame.channels == 1
				assert frame.sample_rate == rate
				assert frame.pcm.len == aac_frame_samples
				assert frame.pts == sample.pts
				assert frame.timescale == sample.timescale
				for offset, value in frame.pcm {
					byte_index := 2 * (index * aac_frame_samples + offset)
					expected := i16(binary.little_endian_u16(reference[byte_index..byte_index + 2]))
					delta := math.abs(int(value) - int(expected))
					max_error = math.max(max_error, delta)
					square_error += f64(delta) * delta
					peak = math.max(peak, math.abs(int(value)))
				}
			}
			count := samples.len * aac_frame_samples
			rms := math.sqrt(square_error / count)
			println('${rate} Hz native encoder, ${count} samples, peak ${peak} LSB, max error ${max_error} LSB, RMS error ${rms:.5f} LSB')
			assert windows.len == 4
			assert kbd_seen
			assert peak > 5000
			assert max_error <= 1
		}
	}
}

struct AacEncoderReference {
	track   Track
	samples []Sample
	pcm     []u8
}

fn aac_encoder_reference(dir string, name string, signal string, rate int, channels int) !AacEncoderReference {
	input := '-f lavfi -i "aevalsrc=${signal}:s=${rate}:d=0.185"'
	return aac_reference_encode(dir, name, input, channels, false)
}

fn aac_reference_encode(dir string, name string, input string, channels int, tns bool) !AacEncoderReference {
	bitrate := channels * 64
	intensity := if channels == 2 { '-aac_is 0' } else { '' }
	tns_option := if tns { 1 } else { 0 }
	return aac_reference_encode_options(dir, name, input, '-b:a ${bitrate}k -aac_pns 0 -aac_tns ${tns_option} ${intensity}')
}

fn aac_reference_encode_options(dir string, name string, input string, options string) !AacEncoderReference {
	ffmpeg := 'ffmpeg -nostdin -hide_banner -loglevel error'
	mp4_path := os.join_path(dir, 'encoded-${name}.mp4')
	pcm_path := os.join_path(dir, 'reference-${name}.s16le')
	adts := os.quoted_path(os.join_path(dir, 'same-packets-${name}.aac'))
	mp4 := os.quoted_path(mp4_path)
	reference_command('${ffmpeg} ${input} -c:a aac -profile:a aac_low ${options} -movflags +empty_moov+default_base_moof -use_editlist 0 ${mp4}')!
	// Copy the same access units to ADTS so the reference includes
	// encoder priming and padding regardless of MP4 timestamps.
	reference_command('${ffmpeg} -i ${mp4} -map 0:a:0 -c:a copy -f adts ${adts}')!
	reference_command('${ffmpeg} -xerror -err_detect explode -c:a aac -f aac -i ${adts} -c:a pcm_s16le -f s16le ${os.quoted_path(pcm_path)}')!

	data := os.read_bytes(mp4_path)!
	fragment := child(boxes(data, 0, data.len)!, 'moof')!
	init := parse_init(data[..fragment.start])!
	assert init.tracks.len == 1
	return AacEncoderReference{
		track:   init.tracks[0]
		samples: demux_fragment(init, data[fragment.start..])!
		pcm:     os.read_bytes(pcm_path)!
	}
}

fn test_aac_stereo_mid_side_masks() ! {
	track := aac_test_track(3, 2)
	config := aac_config(track.config)!
	// CPE with common long sine window and two bands. Each channel has
	// one +1 coefficient per band. The gains make M=1024 and S=256.
	header := '0010000' + '1' + '0000' + '000010' + '0'
	two_bands := '011100010' + '00' + '000' + '10000' + '10000'
	channel_data := '10110100' + two_bands + '10101100' + two_bands
	expected := [[1024.0, 256.0, 1024.0, 256.0], [1280.0, 768.0, 1024.0, 256.0],
		[1280.0, 768.0, 1280.0, 768.0]]
	for index, mask in ['00', '0110', '10'] {
		data := aac_test_bits(header + mask + channel_data + '111')
		unit := aac_access_unit(data, config)!
		left, right := unit.spectra[0].bins, unit.spectra[1].bins
		assert [left[0], right[0], left[4], right[4]] == expected[index]
	}
}

fn test_aac_stereo_rejection_preserves_both_channels() ! {
	track := aac_test_track(3, 2)
	cpe := '0010000'
	// No common window. The left and right shapes and gains differ.
	left := '10110100' + '0001' + '000001' + '0' + '011100001' + '0' + '000' + '10000'
	right := '10110000' + '0000' + '000001' + '0' + '011100001' + '0' + '000' + '10000'
	first := aac_test_bits(cpe + '0' + left + right + '111')
	// Use the same current window and coefficients on both sides. Their
	// previous window and overlap should still differ.
	common := cpe + '1' + '0000' + '000001' + '0'
	channel := '10110100' + '011100001' + '0' + '000' + '10000'
	following := aac_test_bits(common + '00' + channel + channel + '111')
	with_reserved_mask := aac_test_bits(common + '11' + channel + channel + '111')
	truncated_intensity := aac_test_bits(common + '00' + channel + '10110100' + '111000001')
	// Truncate after a complete left channel and the start of the right gain.
	truncated_right := aac_test_bits(cpe + '0' + left + right[..5])
	mut trailing := following.clone()
	trailing << u8(0)
	mut control := new_aac_decoder(track)!
	mut decoder := new_aac_decoder(track)!
	start := aac_test_sample(track, first, 0)
	assert control.decode(start)!.pcm == decoder.decode(start)!.pcm
	assert decoder.channel_state[0].previous_kbd && !decoder.channel_state[1].previous_kbd
	for data in [with_reserved_mask, truncated_intensity, truncated_right, trailing,
		fixture_aac_sample()] {
		if _ := decoder.decode(aac_test_sample(track, data, 1)) {
			assert false, 'accepted malformed CPE or SCE on a stereo track'
		}
	}
	next := aac_test_sample(track, following, 1)
	expected := control.decode(next)!
	actual := decoder.decode(next)!
	assert actual.pcm == expected.pcm
	assert actual.pcm[512 * 2] != actual.pcm[512 * 2 + 1]
	decoder.reset()
	standalone := decode_aac(track, next)!
	assert decoder.decode(next)!.pcm == standalone.pcm
	assert standalone.pcm[256 * 2] == standalone.pcm[256 * 2 + 1]
}

// Return -1 for independent ICS, otherwise the shared window's M/S mode.
// This lets the reference test assert that the encoder exercised each mode.
fn aac_reference_cpe_mode(data []u8, rate int) !int {
	mut r := Bits{
		data: data
	}
	assert aac_next_element(mut r)! == 1
	r.read(4)!
	if r.read(1)! == 0 {
		return -1
	}
	aac_ics(mut r, rate)!
	return int(r.read(2)!)
}

fn test_aac_stereo_matches_encoder_reference() ! {
	$if media_reference ? {
		dir := os.join_path(os.temp_dir(), 'nico-cpe-' + rand.uuid_v4())
		os.mkdir(dir)!
		defer {
			os.rmdir_all(dir) or { panic(err) }
		}
		tone := '0.14*sin(2*PI*440*t)+0.045*sin(2*PI*990*t)'
		names := ['left-only', 'right-only', 'in-phase', 'opposite-phase']
		signals := ['${tone}|0', '0|${tone}', '${tone}|${tone}', '${tone}|-(${tone})']
		for rate in [44100, 48000] {
			mut modes := map[int]bool{}
			for i, signal in signals {
				name := names[i]
				fixture := aac_encoder_reference(dir, '${name}-${rate}', signal, rate,
					2)!
				au_count := fixture.samples.len
				assert au_count == if rate == 44100 {
					9
				} else {
					10
				}
				count := au_count * aac_frame_samples
				assert fixture.pcm.len == count * 4
				mut decoder := new_aac_decoder(fixture.track)!
				mut peaks := [2]int{}
				mut max_error := [2]int{}
				mut square_error := [2]f64{}
				mut max_difference := 0
				mut max_sum := 0
				for index, sample in fixture.samples {
					mode := aac_reference_cpe_mode(sample.data, rate)!
					modes[mode] = true
					assert sample.pts == i64(index) * aac_frame_samples
					assert sample.dts == sample.pts
					frame := decoder.decode(sample)!
					assert frame.channels == 2
					assert frame.sample_rate == rate
					assert frame.pcm.len == aac_frame_samples * 2
					assert frame.pts == sample.pts
					assert frame.timescale == u32(rate)
					for n in 0 .. aac_frame_samples {
						left, right := int(frame.pcm[2 * n]), int(frame.pcm[2 * n + 1])
						max_difference = math.max(max_difference, math.abs(left - right))
						max_sum = math.max(max_sum, math.abs(left + right))
						for channel in 0 .. 2 {
							offset := (index * aac_frame_samples + n) * 4 + channel * 2
							expected := i16(binary.little_endian_u16(fixture.pcm[offset..offset + 2]))
							value := int(frame.pcm[n * 2 + channel])
							delta := math.abs(value - int(expected))
							max_error[channel] = math.max(max_error[channel], delta)
							square_error[channel] += f64(delta) * delta
							peaks[channel] = math.max(peaks[channel], math.abs(value))
						}
					}
				}
				match name {
					'left-only' { assert peaks[0] > 4000 && peaks[1] == 0 }
					'right-only' { assert peaks[1] > 4000 && peaks[0] == 0 }
					'in-phase' { assert peaks[0] > 4000 && peaks[1] > 4000 && max_difference <= 64 }
					else { assert peaks[0] > 4000 && peaks[1] > 4000 && max_sum <= 2 }
				}
				rms_left, rms_right := math.sqrt(square_error[0] / count), math.sqrt(square_error[1] / count)
				println('${rate} Hz ${name}, ${count} per channel, peak ${peaks}, max error ${max_error} LSB, RMS [${rms_left:.5f}, ${rms_right:.5f}] LSB')
				if name == 'in-phase' || name == 'opposite-phase' {
					println('  max |L-R| ${max_difference} LSB, max |L+R| ${max_sum} LSB')
				}
				assert max_error[0] <= 1 && max_error[1] <= 1
			}
			assert modes[-1] && modes[0] && modes[1] && modes[2]
		}
	}
}

fn test_aac_tns_long_band_limits_and_coefficient_compression() ! {
	// Three filters, starting at the 49th SFB boundary. The first is
	// order zero, but still advances the upper boundary to SFB 42.
	skip := '000111' + '00000'
	ascending := '000011' + '00001' + '00' + '0001'
	descending := '000100' + '00010' + '11' + '111' + '010'
	data := aac_test_bits('11' + '1' + skip + ascending + descending)
	for rate in [44100, 48000] {
		mut reader := Bits{
			data: data
		}
		info := AacIcs{
			sequence:     .only_long
			band_offsets: aac_long_band_offsets
			max_sfb:      49
			window_size:  aac_frame_samples
		}
		filters := aac_read_tns(mut reader, info, rate)!
		assert filters.len == 2
		upper := if rate == 48000 { 40 } else { 42 }
		assert filters[0].first == aac_long_band_offsets[39]
		assert filters[0].end == aac_long_band_offsets[upper]
		assert filters[0].order == 1 && !filters[0].reverse
		assert math.abs(filters[0].lpc[0] - math.sin(math.pi / 15.0)) < 1e-12
		assert filters[1].first == aac_long_band_offsets[35]
		assert filters[1].end == aac_long_band_offsets[39]
		assert filters[1].order == 2 && filters[1].reverse
		k1 := -math.sin(math.pi / 17.0)
		k2 := math.sin(2.0 * math.pi / 15.0)
		assert math.abs(filters[1].lpc[0] - k1 * (1.0 + k2)) < 1e-12
		assert math.abs(filters[1].lpc[1] - k2) < 1e-12

		mut limited_reader := Bits{
			data: data
		}
		limited_info := AacIcs{
			...info
			max_sfb: 38
		}
		limited := aac_read_tns(mut limited_reader, limited_info, rate)!
		assert limited.len == 1
		assert limited[0].first == aac_long_band_offsets[35]
		assert limited[0].end == aac_long_band_offsets[38]
	}
}

fn test_aac_tns_uses_each_physical_short_window() ! {
	info := AacIcs{
		sequence:      .eight_short
		max_sfb:       2
		band_offsets:  aac_short_band_offsets
		window_size:   aac_short_samples
		group_lengths: [8]
	}
	// Only windows 0 and 7 have filters. Window 0 has a compressed
	// negative tap. Window 7 has a positive tap and scans backward.
	first := '1' + '0' + '1110' + '001' + '01' + '11'
	last := '1' + '0' + '1110' + '001' + '10' + '001'
	mut reader := Bits{
		data: aac_test_bits(first + '000000' + last)
	}
	filters := aac_read_tns(mut reader, info, 48000)!
	assert filters.len == 2
	assert filters[0].first == 0 && filters[0].end == 8
	assert filters[1].first == 896 && filters[1].end == 904
	mut spectrum := AacSpectrum{
		sequence:    .eight_short
		tns_filters: filters
	}
	spectrum.bins[0] = 1
	spectrum.bins[8] = 2
	spectrum.bins[903] = 3
	spectrum.apply_tns()!
	assert math.abs(spectrum.bins[1] - math.sin(math.pi / 9.0)) < 1e-12
	assert spectrum.bins[8] == 2 && spectrum.bins[128] == 0
	assert math.abs(spectrum.bins[902] + 3.0 * math.sin(math.pi / 7.0)) < 1e-12
	assert spectrum.bins[895] == 0 && spectrum.bins[904] == 0
}

fn aac_test_tns_cpe(left_tns string, right_tns string) []u8 {
	// Shared long sine window, all-band M/S, SFBs 0 and 1.
	header := '0010000' + '1' + '0000' + '000010' + '0' + '10'
	channel := '10110100' + '011100010' + '00' + '0'
	// HCB7 impulses at bin 0 (M) and bin 7 (S), both with scale 1024.
	left := channel + left_tns + '0' + '10000' + '00'
	right := channel + right_tns + '0' + '00' + '01010'
	return aac_test_bits(header + left + right + '111')
}

fn aac_test_tns_long_cpe(enabled bool) []u8 {
	if !enabled {
		return aac_test_tns_cpe('0', '0')
	}
	// TNS present, one filter each. Forward with a 3-bit +1 on the left
	// and reverse with a compressed 4-bit -1 on the right.
	left := '1' + '01' + '0' + '110001' + '00001' + '00' + '001'
	right := '1' + '01' + '1' + '110001' + '00001' + '11' + '111'
	return aac_test_tns_cpe(left, right)
}

fn test_aac_tns_runs_after_mid_side_and_before_overlap() ! {
	track := aac_test_track(3, 2)
	config := aac_config(track.config)!
	shaped := aac_test_tns_long_cpe(true)
	plain := aac_test_tns_long_cpe(false)
	unfiltered := aac_access_unit(plain, config)!
	mut filtered := aac_access_unit(shaped, config)!
	filtered.spectra[0].apply_tns()!
	filtered.spectra[1].apply_tns()!
	assert unfiltered.spectra[0].bins[1] == 0 && unfiltered.spectra[1].bins[6] == 0
	assert filtered.spectra[0].bins[0] == 1024 && filtered.spectra[1].bins[7] == -1024
	assert math.abs(filtered.spectra[0].bins[1] + 1024.0 * math.sin(math.pi / 7.0)) < 1e-10
	assert math.abs(filtered.spectra[1].bins[6] + 1024.0 * math.sin(math.pi / 17.0)) < 1e-10
	assert filtered.spectra[0].bins[8] == 0 && filtered.spectra[1].bins[8] == 0

	mut control := new_aac_decoder(track)!
	mut decoder := new_aac_decoder(track)!
	start := aac_test_sample(track, shaped, 0)
	assert control.decode(start)!.pcm == decoder.decode(start)!.pcm
	// Order 13 in the right channel, after a valid left TNS payload.
	left := '1' + '01' + '0' + '110001' + '00001' + '00' + '001'
	invalid_right := '1' + '01' + '1' + '110001' + '01101'
	bad := aac_test_tns_cpe(left, invalid_right)
	if _ := decoder.decode(aac_test_sample(track, bad, 1)) {
		assert false, 'accepted an out-of-range long-window TNS order'
	} else {
		assert err.msg() == 'AAC-LC TNS filter order exceeds 12'
	}
	// Right signals 12 compressed coefficients but the remaining AU has
	// bits for only a few. The failure is in the coefficient list.
	truncated_right := '1' + '01' + '1' + '110001' + '01100' + '11' + '111'
	truncated := aac_test_tns_cpe(left, truncated_right)
	if _ := decoder.decode(aac_test_sample(track, truncated, 1)) {
		assert false, 'accepted truncated right TNS data'
	} else {
		assert err.msg() == 'truncated or invalid codec bit field'
	}
	next := aac_test_sample(track, plain, 1)
	actual := decoder.decode(next)!
	assert actual.pcm == control.decode(next)!.pcm
	assert actual.pcm != decode_aac(track, next)!.pcm
}

fn aac_test_adts(units [][]u8, frequency_index u32, channels u32) []u8 {
	mut adts := []u8{}
	for data in units {
		length := u32(data.len + 7)
		adts << [u8(0xff), 0xf1, u8(0x40 | (frequency_index << 2) | (channels >> 2)),
			u8(((channels & 3) << 6) | (length >> 11)), u8(length >> 3),
			u8(((length & 7) << 5) | 0x1f), 0xfc]
		adts << data
	}
	return adts
}

struct AacTnsComparison {
	max_error    [2]int
	bypass_error [2]int
	short_count  int
	long_count   int
}

fn aac_compare_tns(track Track, samples []Sample, reference []u8) !AacTnsComparison {
	assert reference.len == samples.len * aac_frame_samples * 4
	mut decoder := new_aac_decoder(track)!
	mut bypass := new_aac_decoder(track)!
	mut max_error := [2]int{}
	mut bypass_error := [2]int{}
	mut short_count := 0
	mut long_count := 0
	for index, sample in samples {
		// The control has the same decoded coefficients and channels.
		// Only the TNS step is omitted, with separate overlap history.
		mut unit := aac_access_unit(sample.data, bypass.config)!
		unit.apply_pns(mut bypass.pns_rng)
		for spectrum in unit.spectra {
			if spectrum.sequence == .eight_short {
				short_count += spectrum.tns_filters.len
			} else {
				long_count += spectrum.tns_filters.len
			}
		}
		frame := decoder.decode(sample)!
		control := bypass.synthesize(unit, sample)
		assert frame.channels == 2 && frame.pcm.len == aac_frame_samples * 2
		assert frame.pts == i64(index) * aac_frame_samples
		for n, value in frame.pcm {
			byte_index := (index * aac_frame_samples * 2 + n) * 2
			expected := int(i16(binary.little_endian_u16(reference[byte_index..byte_index + 2])))
			channel := n % 2
			max_error[channel] = math.max(max_error[channel], math.abs(int(value) - expected))
			bypass_error[channel] = math.max(bypass_error[channel], math.abs(int(control.pcm[n]) - expected))
		}
	}
	return AacTnsComparison{
		max_error:    max_error
		bypass_error: bypass_error
		short_count:  short_count
		long_count:   long_count
	}
}

fn aac_test_tns_transient_pcm() []u8 {
	// Deterministic stereo noise with independent samples and an envelope
	// offset of nine samples on the right. 8192 samples per channel.
	mut seed := u32(18)
	mut pcm := []u8{cap: 8192 * 4}
	for n in 0 .. 8192 {
		for channel in 0 .. 2 {
			seed = seed * u32(1664525) + u32(1013904223)
			noise := f64(seed) / 4294967296.0 - 0.5
			phase := (n + 9 * channel) % 250
			value := u16(i16(math.round(6000.0 * noise * math.exp(-f64(phase) / 65.0))))
			pcm << u8(value & 255)
			pcm << u8(value >> 8)
		}
	}
	return pcm
}

fn test_aac_tns_encoder_stereo_matches_ffmpeg() ! {
	$if media_reference ? {
		dir := os.join_path(os.temp_dir(), 'nico-tns-encoder-' + rand.uuid_v4())
		os.mkdir(dir)!
		defer {
			os.rmdir_all(dir) or { panic(err) }
		}
		pcm_path := os.join_path(dir, 'input.s16le')
		os.write_file_array(pcm_path, aac_test_tns_transient_pcm())!
		for rate in [44100, 48000] {
			input := '-f s16le -ar ${rate} -ac 2 -i ${os.quoted_path(pcm_path)}'
			fixture := aac_reference_encode(dir, 'tns-${rate}', input, 2, true)!
			assert fixture.samples.len == 9
			result := aac_compare_tns(fixture.track, fixture.samples, fixture.pcm)!
			assert result.short_count > 0
			assert result.max_error[0] <= 1 && result.max_error[1] <= 1
			assert result.bypass_error[0] > 32 && result.bypass_error[1] > 32
			println('${rate} Hz encoded TNS, ${fixture.samples.len * aac_frame_samples} samples/channel, long/short filters ${result.long_count}/${result.short_count}, max error L/R ${result.max_error}, bypass ${result.bypass_error} LSB')
		}
	}
}

fn test_aac_tns_long_window_vector_matches_ffmpeg() ! {
	$if media_reference ? {
		dir := os.join_path(os.temp_dir(), 'nico-tns-long-' + rand.uuid_v4())
		os.mkdir(dir)!
		defer {
			os.rmdir_all(dir) or { panic(err) }
		}
		track := aac_test_track(3, 2)
		silence := aac_test_bits('0010000' + '1' + '0000' + '000000' + '0' + '00' + '10110100' +
			'000' + '10110100' + '000' + '111')
		units := [aac_test_tns_long_cpe(true), silence, silence]
		adts := os.join_path(dir, 'long.aac')
		output := os.join_path(dir, 'reference.s16le')
		os.write_file_array(adts, aac_test_adts(units, 3, 2))!
		reference_command('ffmpeg -nostdin -hide_banner -loglevel error -xerror -err_detect explode -c:a aac -f aac -i ${os.quoted_path(adts)} -c:a pcm_s16le -f s16le ${os.quoted_path(output)}')!
		samples := [aac_test_sample(track, units[0], 0), aac_test_sample(track, units[1],
			1),
			aac_test_sample(track, units[2], 2)]
		result := aac_compare_tns(track, samples, os.read_bytes(output)!)!
		assert result.long_count == 2 && result.short_count == 0
		assert result.max_error[0] <= 1 && result.max_error[1] <= 1
		assert result.bypass_error[0] > 32 && result.bypass_error[1] > 32
		println('48 kHz long TNS vector, 3072 samples/channel, max error L/R ${result.max_error}, bypass ${result.bypass_error} LSB')
	}
}

fn test_aac_pns_energy_deltas_are_independent_of_spectral_scalefactors() ! {
	// Noise PCM delta 0, spectral delta +4, noise delta -1, spectral delta 0.
	mut reader := Bits{
		data: aac_test_bits('100000000' + '111001' + '100' + '0')
	}
	scales := aac_scalefactors(mut reader, [13, 7, 13, 0, 7], 170, 1024)!
	assert reader.pos == 19
	assert scales[0] == 1024
	assert scales[1] == math.pow(2.0, 74.0 / 4.0) / 1024
	assert scales[2] == math.pow(2.0, 79.0 / 4.0) / 1024
	assert scales[3] == 0
	assert scales[4] == scales[1]
}

fn test_aac_pns_normalizes_each_short_window_and_correlates_only_masked_bands() ! {
	track := aac_test_track(3, 2)
	config := aac_config(track.config)!
	// One group of eight short windows and two bands. Only band 0 is
	// M/S-marked. The right noise gains are twice the left gains.
	header := '0010000' + '1' + '0100' + '0010' + '1111111' + '0110'
	body := '1101010' + '100000000' + '1010' + '000'
	data := aac_test_bits(header + '10101010' + body + '10101110' + body + '111')
	mut rng := AacPnsRng{}
	mut dot_product := 0.0
	mut independent_left := 0.0
	mut independent_right := 0.0
	for _ in 0 .. 32 {
		mut unit := aac_access_unit(data, config)!
		unit.apply_pns(mut rng)
		left, right := unit.spectra[0].bins, unit.spectra[1].bins
		assert left[0] != left[128]
		for window in 0 .. 8 {
			base := window * 128
			for band in 0 .. 2 {
				mut energy_left := 0.0
				mut energy_right := 0.0
				for bin in base + 4 * band .. base + 4 * (band + 1) {
					energy_left += left[bin] * left[bin]
					energy_right += right[bin] * right[bin]
					if band == 0 {
						assert right[bin] == 2.0 * left[bin]
					} else {
						dot_product += left[bin] * right[bin]
					}
				}
				// Energy is 2^(nrg/2) in AAC units and divided by N² here.
				expected := math.pow(2.0, f64(80 + band) / 2.0) / (128 * 128)
				assert math.abs(energy_left / expected - 1.0) < 1e-12
				assert math.abs(energy_right / (4.0 * expected) - 1.0) < 1e-12
				if band == 1 {
					independent_left += energy_left
					independent_right += energy_right
				}
			}
			assert left[base + 8] == 0 && right[base + 8] == 0
		}
	}
	assert math.abs(dot_product / math.sqrt(independent_left * independent_right)) < 0.20
}

fn aac_test_pns_long_cpe(left_tools string, right_tools string) []u8 {
	// Common long window, one SFB, all-band M/S and identical noise energies.
	header := '0010000' + '1' + '0000' + '000001' + '0' + '10'
	noise := '10101010' + '110100001' + '100000000'
	return aac_test_bits(header + noise + left_tools + noise + right_tools + '111')
}

fn test_aac_pns_ignores_mid_side_when_only_one_channel_uses_noise() ! {
	track := aac_test_track(3, 2)
	config := aac_config(track.config)!
	header := '0010000' + '1' + '0000' + '000001' + '0' + '10'
	noise := '10101010' + '110100001' + '100000000' + '000'
	hcb7 := '10110100' + '011100001' + '0' + '000' + '10000'
	for channel in 0 .. 2 {
		bodies := if channel == 0 { noise + hcb7 } else { hcb7 + noise }
		mut unit := aac_access_unit(aac_test_bits(header + bodies + '111'), config)!
		mut rng := AacPnsRng{}
		unit.apply_pns(mut rng)
		assert unit.spectra[1 - channel].bins[0] == 1024
		assert unit.spectra[1 - channel].bins[1] == 0
		assert unit.spectra[channel].pns.gain_at(0) == 1024
	}
}

fn test_aac_pns_runs_before_tns_and_rejected_access_unit_preserves_state() ! {
	track := aac_test_track(3, 2)
	// Left TNS: one forward 3-bit filter with coefficient +1, 49 bands.
	tns := '0' + '1' + '01' + '0' + '110001' + '00001' + '00' + '001' + '0'
	data := aac_test_pns_long_cpe(tns, '000')
	plain := aac_test_pns_long_cpe('000', '000')
	first := aac_test_sample(track, data, 0)
	mut tested := new_aac_decoder(track)!
	mut control := new_aac_decoder(track)!
	shaped := tested.decode(first)!
	assert control.decode(first)!.pcm == shaped.pcm
	unshaped := decode_aac(track, aac_test_sample(track, plain, 0))!
	assert unshaped.pcm.any(it != 0)
	mut left_differs := false
	for n in 0 .. aac_frame_samples {
		left_differs = left_differs || shaped.pcm[2 * n] != unshaped.pcm[2 * n]
		assert shaped.pcm[2 * n + 1] == unshaped.pcm[2 * n + 1]
		assert unshaped.pcm[2 * n] == unshaped.pcm[2 * n + 1]
	}
	assert left_differs

	// All truncations (including right noise bits) and a full access
	// unit with excess bytes after END must preserve both channels and RNG.
	mut trailing := data.clone()
	trailing << u8(0)
	mut invalid := [trailing]
	for end in 4 .. data.len {
		invalid << data[..end]
	}
	for bytes in invalid {
		if _ := tested.decode(aac_test_sample(track, bytes, 1)) {
			assert false, 'accepted invalid PNS access unit'
		}
	}
	// This access unit gets through parsing and consumes local noise before
	// TNS on the right exceeds the numeric headroom needed for synthesis.
	overflow := aac_test_sample(track, aac_test_pns_tns_overflow(), 1)
	if _ := tested.decode(overflow) {
		assert false, 'accepted unrepresentable TNS output'
	} else {
		assert err.msg() == 'AAC TNS spectrum overflow'
	}
	assert tested.pns_rng.state == control.pns_rng.state
	next := aac_test_sample(track, plain, 1)
	following := tested.decode(next)!
	assert following.pcm == control.decode(next)!.pcm
	assert following.pcm != unshaped.pcm
	tested.reset()
	assert tested.decode(first)!.pcm == shaped.pcm
}

fn aac_test_pns_tns_overflow() []u8 {
	// Eight separate short windows and fourteen bands each.
	header := '0010000' + '1' + '0100' + '1110' + '0000000' + '00'
	all_bands := '111111000' // Section length 7 + 7 + 0.
	left := '00000000' + ('0000' + all_bands).repeat(8) + '000'
	// Noise nrg ramps from 420 to 4075 before the last two windows.
	deltas := '111111111' + '1111111111111110011'.repeat(60) + '1111111111111100100' +
		'0'.repeat(50)
	// Nearly unit feedback across each of the last two windows.
	filter := '1' + '1' + '1110' + '001' + '00' + '1000'
	right := '11111111' + ('1101' + all_bands).repeat(8) + deltas + '01' + '000000' + filter +
		filter + '0'
	return aac_test_bits(header + left + right + '111')
}

const pns_reference_band_count = 6
const pns_reference_dft_size = 256

struct AacPnsLevels {
	total f64
	bands [pns_reference_band_count]f64
}

fn aac_test_pns_levels(pcm []i16, rate int) AacPnsLevels {
	size := pns_reference_dft_size
	assert pcm.len % size == 0
	mut total := 0.0
	for value in pcm {
		total += f64(value) * value
	}
	mut powers := [pns_reference_band_count]f64{}
	for bin in 0 .. size / 2 + 1 {
		hz := bin * rate / size
		band := math.min(hz / 4000, pns_reference_band_count - 1)
		angle := 2.0 * math.pi * f64(bin) / size
		step_cos := math.cos(angle)
		step_sin := math.sin(angle)
		weight := if bin == 0 || bin == size / 2 { 1.0 } else { 2.0 }
		for start := 0; start < pcm.len; start += size {
			mut oscillator_cos := 1.0
			mut oscillator_sin := 0.0
			mut real := 0.0
			mut imaginary := 0.0
			for value in pcm[start..start + size] {
				real += f64(value) * oscillator_cos
				imaginary += f64(value) * oscillator_sin
				next_cos := oscillator_cos * step_cos - oscillator_sin * step_sin
				oscillator_sin = oscillator_sin * step_cos + oscillator_cos * step_sin
				oscillator_cos = next_cos
			}
			powers[band] += weight * (real * real + imaginary * imaginary)
		}
	}
	mut band_rms := [pns_reference_band_count]f64{}
	for band, power in powers {
		band_rms[band] = math.sqrt(power / (size * pcm.len))
	}
	return AacPnsLevels{
		total: math.sqrt(total / pcm.len)
		bands: band_rms
	}
}

fn aac_test_pns_compare_level(actual []i16, reference []i16, rate int, channel int) {
	levels := aac_test_pns_levels(actual, rate)
	oracle := aac_test_pns_levels(reference, rate)
	assert oracle.total > 32 && levels.total > 0
	total_delta := math.abs(20.0 * math.log10(levels.total / oracle.total))
	assert total_delta <= 3
	mut largest_band_delta := 0.0
	mut active_bands := 0
	for band, expected in oracle.bands {
		got := levels.bands[band]
		if expected < 32 {
			assert got <= 64
		} else {
			assert got > 0
			delta := math.abs(20.0 * math.log10(got / expected))
			assert delta <= 6
			largest_band_delta = math.max(largest_band_delta, delta)
			active_bands++
		}
	}
	assert active_bands > 0
	println('${rate} Hz PNS ch${channel}, ${actual.len} samples, RMS ${levels.total:.2f} / ${oracle.total:.2f} LSB, max band RMS delta ${largest_band_delta:.4f} dB')
}

fn aac_test_pns_input(channels int) []u8 {
	// Independent broad-band PCM with a seed separate from the PNS decoder.
	mut random := u32(916)
	mut pcm := []u8{cap: 16384 * channels * 2}
	for _ in 0 .. 16384 * channels {
		random = random * u32(1664525) + u32(1013904223)
		value := u16(i16(int(random >> 18) - 8192))
		pcm << u8(value & 255)
		pcm << u8(value >> 8)
	}
	return pcm
}

fn aac_test_pns_encoder_fixture(dir string, rate int, channels int) ! {
	name := 'pns-${rate}-${channels}'
	pcm_path := os.join_path(dir, name + '.s16le')
	os.write_file_array(pcm_path, aac_test_pns_input(channels))!
	input := '-f s16le -ar ${rate} -ac ${channels} -i ${os.quoted_path(pcm_path)}'
	// Keep PNS and TNS at their defaults and isolate them from intensity stereo.
	options := if channels == 2 { '-b:a 96k -aac_is 0' } else { '-b:a 64k' }
	fixture := aac_reference_encode_options(dir, name, input, options)!
	assert fixture.samples.len == 17
	count := fixture.samples.len * aac_frame_samples
	assert fixture.pcm.len == count * channels * 2
	mut decoder := new_aac_decoder(fixture.track)!
	mut decoded := [][]i16{len: channels, init: []i16{cap: count}}
	mut reference := [][]i16{len: channels, init: []i16{cap: count}}
	mut pns_count := [2]int{}
	for index, sample in fixture.samples {
		unit := aac_access_unit(sample.data, decoder.config)!
		for channel in 0 .. channels {
			pns_count[channel] += unit.spectra[channel].pns.gains.filter(it > 0).len
		}
		frame := decoder.decode(sample)!
		assert frame.sample_rate == rate && frame.channels == channels
		assert frame.pts == i64(index * aac_frame_samples)
		assert frame.pcm.len == aac_frame_samples * channels
		for n, value in frame.pcm {
			pos := (index * aac_frame_samples * channels + n) * 2
			decoded[n % channels] << value
			reference[n % channels] << i16(binary.little_endian_u16(fixture.pcm[pos..pos + 2]))
		}
	}
	for channel in 0 .. channels {
		assert pns_count[channel] > 0
		aac_test_pns_compare_level(decoded[channel], reference[channel], rate, channel)
	}
	println('${rate} Hz / ${channels} channels: group-band PNS counts ${pns_count}')
}

fn test_aac_default_encoder_pns_matches_reference_levels() ! {
	$if media_reference ? {
		dir := os.join_path(os.temp_dir(), 'nico-pns-' + rand.uuid_v4())
		os.mkdir(dir)!
		defer {
			os.rmdir_all(dir) or { panic(err) }
		}
		aac_test_pns_encoder_fixture(dir, 44100, 1)!
		aac_test_pns_encoder_fixture(dir, 44100, 2)!
		aac_test_pns_encoder_fixture(dir, 48000, 2)!
	}
}

fn aac_test_pce_header(rate_bits string, front_element string) string {
	// Program 9, LC, one front element, DSE tag 15, no mixdown.
	return '1001' + '01' + rate_bits + '0001' + '0000' + '0000' + '00' + '001' + '0000' + '000' +
		front_element + '1111'
}

fn aac_test_pce_comment(header string) string {
	return header + '1'.repeat((8 - header.len % 8) % 8) + '00000010' + '0101010110010110'
}

fn aac_test_pce_track(frequency u32, asc string) Track {
	original := aac_test_track(frequency, 0)
	asc_bytes := aac_test_bits(asc)
	mut esds := original.config[..26].clone()
	esds[5] += u8(asc_bytes.len - 2)
	esds[10] += u8(asc_bytes.len - 2)
	esds[25] = u8(asc_bytes.len)
	esds << asc_bytes
	esds << original.config[28..]
	return Track{
		...original
		config: esds
	}
}

fn test_aac_program_configuration_decodes_tagged_mono_and_stereo() ! {
	for frequency, rate_bits in ['0011', '0100'] {
		asc := '00010' + rate_bits + '0000' + '000'
		for layout, front_element in ['00111', '10111'] { // SCE/CPE, both with tag 7.
			channels := layout + 1
			header := aac_test_pce_header(rate_bits, front_element)
			track := aac_test_pce_track(u32(frequency + 3), aac_test_pce_comment(asc + header) +
				'010101101110010100000000') // sync extension: SBR absent
			mut decoder := new_aac_decoder(track)!
			assert decoder.config.channels == channels
			baseline := aac_test_track(u32(frequency + 3), u32(channels))
			mut control := new_aac_decoder(baseline)!
			// Repeated declared DSE tags are legal. Include an escaped, aligned
			// DSE and an unaligned DSE with a nonempty payload.
			program := aac_test_pce_comment('101' + header)
			escaped_dse := '1100000' + '10011111' + '11111111' + '00000001' + '1' +
				'01101001'.repeat(256)
			unaligned_dse := '10011110' + '00000001' + '10110101'
			gain := '10110100'
			ics := '0000' + '000001' + '0'
			band := '011100001' + '0' + '000'
			channel := gain + ics + band + '10000'
			audio := if channels == 1 {
				'0000111' + channel
			} else {
				'0010111' + '0' + channel + gain + ics + band + '01010'
			}
			for index, bits in [program + escaped_dse + audio + unaligned_dse, audio, audio] {
				actual := decoder.decode(aac_test_sample(track, aac_test_bits(bits + '111'),
					index))!
				expected := control.decode(aac_test_sample(baseline, aac_test_bits(audio + '111'),
					index))!
				assert actual.pcm == expected.pcm
				assert actual.channels == expected.channels
				assert actual.sample_rate == expected.sample_rate
				assert actual.pts == expected.pts
				assert actual.pcm.any(it != 0)
			}
		}
	}
}

fn test_aac_rejects_invalid_program_configurations() ! {
	asc := '00010' + '0100' + '0000' + '000'
	header := aac_test_pce_header('0100', '00111')
	// Field changes are relative to the first bit of program_config_element.
	for offset, value in {
		4:  '00' // PCE Main profile, ASC LC.
		6:  '0011' // PCE 48 kHz, ASC 44.1 kHz.
		10: '0010' // two fronts
		14: '0001' // side
		18: '0001' // back
		22: '01' // LFE
		27: '0001' // coupling
		31: '100' // mixdown
	} {
		altered := header[..offset] + value + header[offset + value.len..]
		track := aac_test_pce_track(4, aac_test_pce_comment(asc + altered))
		if _ := new_aac_decoder(track) {
			assert false, 'accepted invalid PCE field at bit ${offset}'
		}
	}
	duplicate_assoc := header[..24] + '010' + header[27..] + '1111'
	for bits in [asc, asc + header, aac_test_pce_comment(asc + header)[..64],
		aac_test_pce_comment(asc + duplicate_assoc), aac_test_pce_comment(asc[..13] + '100' + header),
		aac_test_pce_comment(asc[..5] + '0101' + asc[9..] + header[..6] + '0101' + header[10..])] {
		if _ := new_aac_decoder(aac_test_pce_track(4, bits)) {
			assert false, 'accepted unsupported or truncated AAC configuration ${bits}'
		}
	}
}

fn test_aac_rejects_conflicting_program_elements_without_changing_overlap() ! {
	asc := '00010' + '0100' + '0000' + '000'
	header := aac_test_pce_header('0100', '00111')
	track := aac_test_pce_track(4, aac_test_pce_comment(asc + header))
	program := aac_test_pce_comment('101' + header)
	other_program_tag := aac_test_pce_comment('101' + '1000' + header[4..])
	other_audio_tag := aac_test_pce_comment('101' + aac_test_pce_header('0100', '00110'))
	other_data_tag := aac_test_pce_comment('101' + header[..header.len - 4] + '1110')
	other_rate := aac_test_pce_comment('101' + aac_test_pce_header('0011', '00111'))
	audio := '0000111' + '10110100' + '0000' + '000001' + '0' + '011100001' + '0' + '000' + '10000'
	good := aac_test_bits(audio + '111')
	mut decoder := new_aac_decoder(track)!
	mut clean := new_aac_decoder(track)!
	decoder.decode(aac_test_sample(track, good, 0))!
	clean.decode(aac_test_sample(track, good, 0))!
	for bits in [other_program_tag + audio, other_audio_tag + audio, other_data_tag + audio,
		other_rate + audio, program + program + audio, audio + program, '1100000' + program + audio,
		'10011101' + '00000000' + audio, '10011110' + '00001000' + '00000000', '0000110' + audio[7..],
		'001' + audio[3..], audio + audio, program] {
		if _ := decoder.decode(aac_test_sample(track, aac_test_bits(bits + '111'), 1)) {
			assert false, 'accepted invalid in-band AAC configuration ${bits}'
		}
	}
	next := aac_test_sample(track, good, 1)
	assert decoder.decode(next)!.pcm == clean.decode(next)!.pcm
	predefined := aac_test_track(4, 1)
	if _ := decode_aac(predefined, aac_test_sample(predefined, aac_test_bits(program + audio + '111'),
		0))
	{
		assert false, 'accepted an in-band PCE with a predefined channel configuration'
	}
}

fn test_aac_predefined_configuration_keeps_audio_tag_after_success() ! {
	track := aac_test_track(4, 1)
	original := aac_test_units()[0]
	mut tagged := original.clone()
	tagged[0] |= 0x0e // Set the SCE tag to 7.
	truncated := original[..original.len - 1]
	mut decoder := new_aac_decoder(track)!
	if _ := decoder.decode(aac_test_sample(track, truncated, 0)) {
		assert false, 'accepted a truncated first AU'
	}
	assert decoder.decode(aac_test_sample(track, tagged, 0))!.pcm.any(it != 0)
	if _ := decoder.decode(aac_test_sample(track, original, 1)) {
		assert false, 'accepted audio tag 0 after tag 7'
	}
	decoder.reset()
	assert decoder.decode(aac_test_sample(track, original, 0))!.pcm.any(it != 0)
}

fn test_aac_pce_encoder_pcm_matches_ffmpeg() ! {
	$if media_reference ? {
		dir := os.join_path(os.temp_dir(), 'nico-aac-pce-' + rand.uuid_v4())
		os.mkdir(dir)!
		defer {
			os.rmdir_all(dir) or { panic(err) }
		}
		for rate in [44100, 48000] {
			for channels in [1, 2] {
				signal := '0.14*sin(2*PI*440*t)' +
					if channels == 2 { '|0.08*sin(2*PI*990*t)' } else { '' }
				name := 'pce-${rate}-${channels}'
				input := '-f lavfi -i "aevalsrc=${signal}:s=${rate}:d=0.185"'
				options := '-aac_pce 1 -b:a ${channels * 64}k -aac_pns 0 -aac_tns 0 -aac_is 0'
				fixture := aac_reference_encode_options(dir, name, input, options)!
				mut decoder := new_aac_decoder(fixture.track)!
				assert decoder.config.program != none
				assert decoder.config.channels == channels
				assert fixture.samples.len == if rate == 44100 {
					9
				} else {
					10
				}
				count := fixture.samples.len * aac_frame_samples
				assert fixture.pcm.len == count * channels * 2
				mut peaks := [2]int{}
				mut max_errors := [2]int{}
				mut square_errors := [2]f64{}
				for index, sample in fixture.samples {
					frame := decoder.decode(sample)!
					assert frame.pts == i64(index) * aac_frame_samples
					assert frame.sample_rate == rate && frame.channels == channels
					assert frame.pcm.len == aac_frame_samples * channels
					for n, value in frame.pcm {
						channel := n % channels
						offset := 2 * (index * aac_frame_samples * channels + n)
						expected := int(i16(binary.little_endian_u16(fixture.pcm[offset..offset + 2])))
						delta := math.abs(int(value) - expected)
						peaks[channel] = math.max(peaks[channel], math.abs(int(value)))
						max_errors[channel] = math.max(max_errors[channel], delta)
						square_errors[channel] += f64(delta) * delta
					}
				}
				for channel in 0 .. channels {
					rms := math.sqrt(square_errors[channel] / count)
					println('${name} channel ${channel}, ${count} samples, max ${max_errors[channel]} LSB, RMS ${rms:.5f} LSB')
					assert peaks[channel] > 1500
					assert max_errors[channel] <= 1
				}
			}
		}
	}
}

fn aac_test_pulse_mono(window_bits string, pulse bool) []u8 {
	// Gain 180; two HCB7 bands, with scalefactor delta +1 in the second.
	header := '0000000' + '10110100' + window_bits + '000010' + '0' + '011100010' + '0' + '1010'
	if pulse {
		// Start at SFB 0. Offsets 0,1,1,4 hit bins 0,1,2,6.
		points := '000000010' + '000010011' + '000010100' + '001000001'
		// [1,-1,0,0] and [0,0,1,0], no TNS or gain control.
		return aac_test_bits(header + '1' + '11' + '000000' + points + '00' + '110001' + '0' + '0' +
			'1000' + '111')
	}
	// Direct Huffman representation of [3,-4,-4,0] and [0,0,2,0].
	return aac_test_bits(header + '000' + '11111000101' + '111100111' + '0' + '1101100' + '111')
}

fn test_aac_pulse_restores_signed_coefficients_before_inverse_quantization() ! {
	for frequency in [u32(3), 4] {
		track := aac_test_track(frequency, 1)
		config := aac_config(track.config)!
		for window_bits in ['0000', '0011', '0110'] { // Only-long, long-start KBD, long-stop.
			coded := aac_test_pulse_mono(window_bits, true)
			direct := aac_test_pulse_mono(window_bits, false)
			actual := aac_access_unit(coded, config)!.spectra[0]
			expected := aac_access_unit(direct, config)!.spectra[0]
			assert actual.bins == expected.bins
			assert actual.bins[0] > 0 && actual.bins[1] < 0 && actual.bins[2] < 0
			assert actual.bins[3] == 0 && actual.bins[6] > 0
			frame := decode_aac(track, aac_test_sample(track, coded, 0))!
			assert frame.pcm == decode_aac(track, aac_test_sample(track, direct, 0))!.pcm
			assert frame.pcm.any(it != 0)
		}
	}
}

fn test_aac_pulse_zero_band_uses_scalefactor_index_zero() ! {
	track := aac_test_track(4, 1)
	config := aac_config(track.config)!
	header := '0000000' + '00000000' + '0000' + '000010' + '0'
	// Two ZERO_HCB bands; start at SFB 1 and hit its first bin twice.
	coded := aac_test_bits(header + '000000010' + '1' + '01' + '000001' + '000000001' +
		'000000010' + '00' + '111')
	// Same spectrum using SFB 1 with HCB7, scalefactor 0 and a single -3 at bin 4.
	direct := aac_test_bits(header + '000000001' + '011100001' + '0' + '000' + '11100111' + '0' +
		'111')
	actual := aac_access_unit(coded, config)!.spectra[0].bins
	expected := aac_access_unit(direct, config)!.spectra[0].bins
	assert actual == expected
	assert actual[4] < 0 // This difference from zero is below s16 PCM resolution.
	assert actual[3] == 0 && actual[5] == 0
}

fn test_aac_pulse_validates_transform_bands_and_magnitude() ! {
	track := aac_test_track(4, 1)
	config := aac_config(track.config)!
	// All 49 bands use ZERO_HCB. Four cumulative offsets end at bin 1023 or 1024.
	top := '0000000' + '00000000' + '0000' + '110001' + '0' + '00001111110010' + '1' + '11' +
		'110000' + '111110001'.repeat(3)
	last_bin := aac_test_bits(top + '000101111' + '00' + '111')
	last_value := aac_access_unit(last_bin, config)!.spectra[0].bins[1023]
	assert last_value == -math.pow(15, 4.0 / 3.0) / f64(u64(1) << 35)
	base := '0000000' + '10110100'
	long := base + '0000' + '000001' + '0'
	book7 := long + '011100001' + '0' + '1'
	book11 := long + '101100001' + '0' + '1' + '00' + '000000' + '000000001' + '00'
	escape := '111111110' + '11111111111'
	mut decoder := new_aac_decoder(track)!
	mut control := new_aac_decoder(track)!
	good := aac_test_sample(track, aac_test_pulse_mono('0000', true), 0)
	assert decoder.decode(good)!.pcm == control.decode(good)!.pcm
	for sign in ['0', '1'] {
		// HCB11 (ESC, 0), sign, escaped magnitude 8190, then (0,0).
		maximum := aac_test_bits(book11 + '111000010' + sign + escape + '0' + '0000' + '111')
		assert aac_access_unit(maximum, config)!.spectra[0].bins[0] != 0
		too_large := aac_test_bits(book11 + '111000010' + sign + escape + '1' + '0000' + '111')
		if _ := decoder.decode(aac_test_sample(track, too_large, 1)) {
			assert false, 'accepted pulse-adjusted magnitude 8192'
		} else {
			assert err.msg() == 'AAC pulse-adjusted coefficient exceeds 8191'
		}
	}
	for reason, bits in {
		'AAC pulse start band is out of range':         book7 + '00' + '110001' + '000000001'
		'AAC pulse position exceeds the coded bands':   book7 + '00' + '000000' + '001000001'
		'AAC pulse position exceeds the transform':     top + '000110001'
		'AAC pulse data is forbidden in short windows': base + '0100' + '0001' + '1111111' +
			'0111001' + '0' + '1'
		'unsupported AAC pulse target in a PNS band':   long + '110100001' + '100000000' + '1' +
			'00' + '000000' + '000000001'
		'truncated or invalid codec bit field':         book7 + '11' + '000000'
	} {
		if _ := decoder.decode(aac_test_sample(track, aac_test_bits(bits), 1)) {
			assert false, 'accepted invalid pulse vector for ${reason}'
		} else {
			assert err.msg() == reason
		}
	}
	assert decoder.pns_rng.state == control.pns_rng.state
	next := aac_test_sample(track, good.data, 1)
	assert decoder.decode(next)!.pcm == control.decode(next)!.pcm
}

fn aac_test_pulse_stereo(pulse bool, pns bool, tns bool) []u8 {
	// Common long window, two bands, M/S mask active for both.
	header := '0010000' + '1' + '0000' + '000010' + '0' + '10'
	channel := '10110100' + '011100001'
	sections := if pns { '110100001' + '0' + '100000000' } else { '000000001' + '0' }
	pulse_data := if pulse {
		'1' + '10' + '000000' + '000000010' + '000010011' + '000010100'
	} else {
		'0'
	}
	mid := if pulse { '110001' + '0' } else { '11111000101' + '111100111' }
	// One forward TNS filter, length 49, order 1, coefficient +1, only on the left.
	filter := if tns { '1' + '01' + '0' + '110001' + '00001' + '00' + '001' } else { '0' }
	left := channel + sections + pulse_data + filter + '0' + mid
	right := channel + sections + '000' + '10000'
	return aac_test_bits(header + left + right + '111')
}

fn test_aac_pulse_precedes_mid_side_noise_and_tns() ! {
	track := aac_test_track(3, 2)
	coded := aac_test_pulse_stereo(true, true, true)
	direct := aac_test_pulse_stereo(false, true, true)
	config := aac_config(track.config)!
	mut unit := aac_access_unit(coded, config)!
	assert unit.spectra[0].bins[0] > unit.spectra[1].bins[0]
	assert unit.spectra[0].bins[4] == 0 && unit.spectra[1].bins[4] == 0
	mut rng := AacPnsRng{}
	unit.apply_pns(mut rng)
	assert unit.spectra[0].bins[4] == unit.spectra[1].bins[4] && unit.spectra[0].bins[4] != 0
	unit.spectra[0].apply_tns()!
	assert unit.spectra[0].bins[4] != unit.spectra[1].bins[4]
	mut decoder := new_aac_decoder(track)!
	mut control := new_aac_decoder(track)!
	for index in 0 .. 3 {
		sample := aac_test_sample(track, coded, index)
		actual := decoder.decode(sample)!
		expected := control.decode(aac_test_sample(track, direct, index))!
		assert actual.pcm == expected.pcm
		assert actual.pcm.any(it != 0)
		assert decoder.pns_rng.state == control.pns_rng.state
	}
}

fn test_aac_pulse_pcm_matches_ffmpeg() ! {
	$if media_reference ? {
		dir := os.join_path(os.temp_dir(), 'nico-aac-pulse-' + rand.uuid_v4())
		os.mkdir(dir)!
		defer {
			os.rmdir_all(dir) or { panic(err) }
		}
		for frequency, channels in [u32(1), 2] {
			frequency_index := u32(frequency + 3)
			track := aac_test_track(frequency_index, channels)
			au := if channels == 1 {
				aac_test_pulse_mono('0000', true)
			} else {
				aac_test_pulse_stereo(true, false, true)
			}
			aus := [au, au, au]
			input := os.join_path(dir, 'pulse-${channels}.aac')
			output := os.join_path(dir, 'pulse-${channels}.s16le')
			os.write_file_array(input, aac_test_adts(aus, frequency_index, channels))!
			reference_command('ffmpeg -nostdin -hide_banner -loglevel error -xerror -err_detect explode -c:a aac -f aac -i ${os.quoted_path(input)} -c:a pcm_s16le -f s16le ${os.quoted_path(output)}')!
			reference := os.read_bytes(output)!
			count := aus.len * aac_frame_samples
			assert reference.len == count * int(channels) * 2
			mut decoder := new_aac_decoder(track)!
			mut max_errors := [2]int{}
			mut square_errors := [2]f64{}
			for index, data in aus {
				frame := decoder.decode(aac_test_sample(track, data, index))!
				assert frame.pcm.len == aac_frame_samples * int(channels)
				assert frame.pts == i64(index) * aac_frame_samples
				assert frame.pcm.any(it != 0)
				for n, value in frame.pcm {
					channel := n % int(channels)
					offset := 2 * (index * aac_frame_samples * int(channels) + n)
					expected := i16(binary.little_endian_u16(reference[offset..offset + 2]))
					delta := math.abs(int(value) - int(expected))
					max_errors[channel] = math.max(max_errors[channel], delta)
					square_errors[channel] += f64(delta) * delta
				}
			}
			for channel in 0 .. int(channels) {
				rms := math.sqrt(square_errors[channel] / count)
				println('pulse ${track.timescale} Hz ${channels} ch, channel ${channel}, ${count} samples, max ${max_errors[channel]} LSB, RMS ${rms:.5f} LSB')
				assert max_errors[channel] <= 1
			}
		}
	}
}

fn aac_test_fill_audio() string {
	// One spectral band and one PNS band in a long sine window.
	return '0000000' + '10110100' + '0000' + '000010' + '0' + '011100001' + '110100001' + '0' +
		'100000000' + '000' + '10000'
}

fn test_aac_reserved_fill_preserves_pcm_and_resumes_at_the_next_element() ! {
	track := aac_test_track(4, 1)
	audio := aac_test_fill_audio()
	// The low nibble looks like SBR. It is opaque data within the type 5 FIL.
	single := '1100001' + '01011101'
	// Count 15 with escape 0 encodes 14 payload bytes.
	escaped_minimum := '1101111' + '00000000' + '01011110' + '11110101'.repeat(13)
	// Escape 255 permits 269 bytes, starting at an unaligned bit position.
	escaped_maximum := '1101111' + '11111111' + '01011101' + '11001110'.repeat(268)
	ordinary_fill := '1100001' + '00001101'
	mut tested := new_aac_decoder(track)!
	mut control := new_aac_decoder(track)!
	for index, bits in [single + audio, audio + escaped_minimum,
		audio + escaped_maximum + ordinary_fill + single, '1100000' + single + audio + ordinary_fill] {
		actual := tested.decode(aac_test_sample(track, aac_test_bits(bits + '111'), index))!
		expected := control.decode(aac_test_sample(track, aac_test_bits(audio + '111'),
			index))!
		assert actual.pcm == expected.pcm && actual.pcm.any(it != 0)
		assert actual.pts == expected.pts && actual.timescale == expected.timescale
		assert tested.pns_rng.state == control.pns_rng.state
	}
}

fn test_aac_reserved_fill_rejects_bad_lengths_end_and_separate_extensions() ! {
	track := aac_test_track(4, 1)
	audio := aac_test_fill_audio()
	valid := aac_test_bits(audio + '111')
	single := '1100001' + '01011101'
	mut tested := new_aac_decoder(track)!
	mut control := new_aac_decoder(track)!
	assert tested.decode(aac_test_sample(track, valid, 0))!.pcm == control.decode(aac_test_sample(track,
		valid, 0))!.pcm
	for reason, bits in {
		'truncated AAC fill payload':           audio + '1100010' + '01011101' + '111'
		'truncated or invalid codec bit field': audio + '1101111'
		'missing AAC audio element':            single + single + '111'
		'extra data after AAC end element':     audio + single + '111' + '00000000'
	} {
		if _ := tested.decode(aac_test_sample(track, aac_test_bits(bits), 1)) {
			assert false, 'accepted invalid AAC fill for ${reason}'
		} else {
			assert err.msg() == reason
		}
	}
	// A real second FIL must be parsed. Its type cannot be hidden by type 5.
	for value, ext in {
		11: '1011'
		12: '1100'
		13: '1101'
		14: '1110'
		15: '1111'
	} {
		second_fill := '1100001' + ext + '0000'
		data := aac_test_bits(audio + single + second_fill + '111')
		if _ := tested.decode(aac_test_sample(track, data, 1)) {
			assert false, 'accepted separate AAC fill of type ${value}'
		} else {
			assert err.msg() == 'unsupported AAC fill extension type ${value}'
		}
	}
	assert tested.pns_rng.state == control.pns_rng.state
	assert tested.decode(aac_test_sample(track, valid, 1))!.pcm == control.decode(aac_test_sample(track,
		valid, 1))!.pcm
}

fn test_aac_intensity_restores_gain_and_explicit_ms_phase() ! {
	track := aac_test_track(3, 2)
	config := aac_config(track.config)!
	header := '0010000' + '1' + '0000' + '000010' + '0'
	// Left has two +1 coefficients at scale 1024. Right positions +4, -4
	// are coded as +4 and -8, even though the codebook changes from 14 to 15.
	left := '10110100' + '011100010' + '00' + '000' + '10000' + '10000'
	right := '00000000' + '111000001' + '111100001' + '111001' + '11111000' + '000'
	for i, mask in ['00', '0110', '10'] {
		data := aac_test_bits(header + mask + left + right + '111')
		mut unit := aac_access_unit(data, config)!
		assert unit.spectra[1].bins[0] == 0 && unit.spectra[1].bins[4] == 0
		unit.apply_intensity()!
		assert unit.spectra[0].bins[0] == 1024 && unit.spectra[0].bins[4] == 1024
		first := if i == 1 { 512 } else { -512 }
		assert unit.spectra[1].bins[0] == first
		assert unit.spectra[1].bins[4] == 2048
	}
}

fn test_aac_intensity_copies_left_pns_to_each_grouped_short_window() ! {
	track := aac_test_track(4, 2)
	config := aac_config(track.config)!
	// Two groups of 2 and 6 windows; explicit M/S bit only in the first group.
	header := '0010000' + '1' + '0100' + '0001' + '1011111' + '01' + '10'
	left := '10110100' + '1101001'.repeat(2) + '100000000' + '0' + '000'
	// HCB14 in both groups, position +4 then +4 (zero delta).
	right := '00000000' + '1110001'.repeat(2) + '111001' + '0' + '000'
	data := aac_test_bits(header + left + right + '111')
	mut unit := aac_access_unit(data, config)!
	mut rng := AacPnsRng{}
	unit.apply_pns(mut rng)
	state := rng.state
	assert state != AacPnsRng{}.state
	unit.apply_intensity()!
	assert state == rng.state
	for window in 0 .. 8 {
		base := window * aac_short_samples
		gain := if window < 2 { 0.5 } else { -0.5 }
		assert unit.spectra[0].bins[base] != 0
		for bin in base .. base + 4 {
			assert unit.spectra[1].bins[bin] == gain * unit.spectra[0].bins[bin]
		}
	}
}

fn test_aac_intensity_rejects_placement_excessive_position_and_pulse() ! {
	track := aac_test_track(4, 2)
	control := aac_test_tns_long_cpe(false)
	header := '0010000' + '1' + '0000' + '000010' + '0' + '00'
	left := '10110100' + '011100010' + '00' + '000' + '10000' + '10000'
	intensity := '00000000' + '111100010'
	no_common := '0010000' + '0'
	ics := '0000' + '000010' + '0'
	mut decoder := new_aac_decoder(track)!
	mut baseline := new_aac_decoder(track)!
	good := aac_test_sample(track, control, 0)
	assert decoder.decode(good)!.pcm == baseline.decode(good)!.pcm
	expected := ['unsupported AAC section codebook 15', 'unsupported AAC section codebook 15',
		'unsupported AAC intensity position', 'unsupported AAC pulse target in an intensity band']
	for index, bits in [header + intensity,
		no_common + left[..8] + ics + left[8..] + intensity[..8] + ics + intensity[8..],
		header +
			left + intensity + '1111111111111110011'.repeat(2),
		header + left + intensity +
			'00' + '1' + '00000000000000001' + '00'] {
		if _ := decoder.decode(aac_test_sample(track, aac_test_bits(bits + '111'), 1)) {
			assert false, 'accepted invalid AAC intensity syntax'
		} else {
			assert err.msg() == expected[index]
		}
	}
	next := aac_test_sample(track, control, 1)
	assert decoder.decode(next)!.pcm == baseline.decode(next)!.pcm
}

fn aac_test_stereo_matrix_input(rate int, signal string) []u8 {
	mut pcm := []u8{cap: 16384 * 4}
	mut state := u32(916)
	for n in 0 .. 16384 {
		t := 2 * math.pi * (f64(n) / f64(rate))
		state = state * u32(1664525) + u32(1013904223)
		noise := (f64(state >> 16) - 32768) / 32768
		left, right := match signal {
			'tones' {
				0.16 * math.sin(440 * t) + 0.09 * math.sin(6700 * t), 0.14 * math.sin(440 * t +
					0.3) + 0.08 * math.sin(8900 * t)
			}
			'attacks' {
				env := if (n / 3072) % 2 == 1 { math.pow(0.82, f64(n % 3072) / 24) } else { 0.001 }
				env * (0.3 * noise + 0.16 * math.sin(3000 * t)), env * (0.23 * noise +
					0.14 * math.sin(7000 * t))
			}
			else {
				0.08 * math.sin(90 * t) + 0.13 * noise, 0.05 * math.sin(330 * t) - 0.10 * noise
			}
		}
		for value in [left, right] {
			word := u16(i16(math.round(value * 32767)))
			pcm << u8(word)
			pcm << u8(word >> 8)
		}
	}
	return pcm
}

struct AacStereoMatrixCoverage {
mut:
	windows     [4]int
	is_bands    [2]int
	is_with_pns int
	tns_filters int
}

fn aac_test_stereo_matrix_compare(fixture AacEncoderReference, rate int, name string, mut coverage AacStereoMatrixCoverage) ! {
	assert fixture.samples.len == 17
	count := fixture.samples.len * aac_frame_samples
	assert fixture.pcm.len == count * 4
	mut decoder := new_aac_decoder(fixture.track)!
	mut actual := [2][]i16{}
	mut expected := [2][]i16{}
	mut pns_used := false
	for i, sample in fixture.samples {
		unit := aac_access_unit(sample.data, decoder.config)!
		coverage.windows[int(unit.spectra[0].sequence)]++
		for spectrum in unit.spectra {
			pns_used = pns_used || spectrum.pns.gains.len > 0
			coverage.tns_filters += spectrum.tns_filters.len
		}
		for band, gain in unit.spectra[1].intensity_gains {
			if gain != 0 {
				polarity := if gain < 0 { 0 } else { 1 }
				coverage.is_bands[polarity]++
				assert unit.ms_mode != 2 // FFmpeg differs on the implicit IS phase.
				if unit.spectra[0].pns.gain_at(band) > 0 {
					coverage.is_with_pns++
				}
			}
		}
		frame := decoder.decode(sample)!
		assert frame.sample_rate == rate && frame.channels == 2
		assert frame.pts == i64(i) * aac_frame_samples && sample.dts == frame.pts
		assert sample.duration == aac_frame_samples && frame.timescale == u32(rate)
		assert frame.pcm.len == aac_frame_samples * 2
		for n, value in frame.pcm {
			pos := (i * aac_frame_samples * 2 + n) * 2
			actual[n % 2] << value
			expected[n % 2] << i16(binary.little_endian_u16(fixture.pcm[pos..pos + 2]))
		}
	}
	for channel in 0 .. 2 {
		if pns_used {
			println('${name}, ch${channel}:')
			aac_test_pns_compare_level(actual[channel], expected[channel], rate, channel)
			continue
		}
		mut max_error := 0
		mut square_error := f64(0)
		for i, value in actual[channel] {
			delta := math.abs(int(value) - int(expected[channel][i]))
			max_error = math.max(max_error, delta)
			square_error += f64(delta) * delta
		}
		println('${name} ch${channel}, ${count} samples, max ${max_error} LSB, RMS ${math.sqrt(square_error / count):.5f} LSB')
		assert max_error <= 1
	}
}

fn test_aac_lc_stereo_encoder_matrix() ! {
	$if media_reference ? {
		dir := os.join_path(os.temp_dir(), 'nico-aac-matrix-' + rand.uuid_v4())
		os.mkdir(dir)!
		defer {
			os.rmdir_all(dir) or { panic(err) }
		}
		for rate in [44100, 48000] {
			for variant in ['default', 'is-off', 'pns-off'] {
				mut coverage := AacStereoMatrixCoverage{}
				switches := match variant {
					'is-off' { '-aac_is 0' }
					'pns-off' { '-aac_pns 0' }
					else { '' }
				}
				for signal in ['tones', 'attacks', 'noise'] {
					input_path := os.join_path(dir, '${rate}-${signal}.s16le')
					os.write_file_array(input_path, aac_test_stereo_matrix_input(rate,
						signal))!
					input := '-f s16le -ar ${rate} -ac 2 -i ${os.quoted_path(input_path)}'
					for bitrate in [48, 96] {
						name := 'matrix-${rate}-${variant}-${signal}-${bitrate}'
						fixture := aac_reference_encode_options(dir, name, input, '-b:a ${bitrate}k ${switches}')!
						aac_test_stereo_matrix_compare(fixture, rate, name, mut coverage)!
					}
				}
				println('matrix ${rate} ${variant}, windows ${coverage.windows}, IS ${coverage.is_bands}, PNS-source IS ${coverage.is_with_pns}, TNS ${coverage.tns_filters}')
				assert coverage.windows.all(it > 0)
				if variant == 'is-off' {
					assert coverage.is_bands == [0, 0]!
				} else {
					assert coverage.is_bands.all(it > 0)
				}
			}
		}
	}
}
