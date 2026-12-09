module main

import crypto.sha256
import media
import os

fn test_stream_index_and_http_bounds() {
	prefix := '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-MAP:URI="init.mp4"\n'
	mut segments := ''
	for i in 0 .. stream_max_segments {
		segments += '#EXTINF:1.600,\nseg${i}.m4s\n'
	}
	assert stream_segment_count(prefix + segments + '#EXT-X-ENDLIST\n')! == stream_max_segments
	for invalid in [prefix + segments,
		prefix + segments + '#EXTINF:1.600,\nseg40.m4s\n#EXT-X-ENDLIST\n',
		prefix +
			'#EXTINF:1.600,\nseg1.m4s\n#EXT-X-ENDLIST\n',
		prefix +
			'#EXTINF:1.600,\nhttps://example.invalid/seg0.m4s\n#EXT-X-ENDLIST\n'] {
		if _ := stream_segment_count(invalid) {
			assert false, 'invalid index admitted'
		}
	}
	index := StreamIndex{
		count: 20
	}
	assert index.segment_at(0) == 0
	assert index.segment_at(stream_segment_ns - 1) == 0
	assert index.segment_at(stream_segment_ns) == 1
	assert index.segment_at(index.duration()) == 19

	assert stream_content_length('HTTP/1.0 200 OK\r\nContent-Length: 21', 21)! == 21
	for invalid in ['HTTP/1.0 302 Redirect\r\nContent-Length: 20',
		'HTTP/1.1 200 OK\r\nContent-Length: 20\r\ncontent-length: 20',
		'HTTP/1.1 200 OK\r\nContent-Length: 21', 'HTTP/1.1 200 OK\r\nContent-Length: 0',
		'HTTP/1.1 200 OK\r\nContent-Length: 20\r\nTransfer-Encoding: chunked'] {
		if _ := stream_content_length(invalid, 20) {
			assert false, 'invalid HTTP framing admitted'
		}
	}
}

fn test_stream_decode_with_generated_fixture() {
	folder := os.getenv('NICO_STREAM_TESTDATA')
	if folder == '' {
		return
	}
	manifest := os.read_file(os.join_path(folder, 'clip.m3u8'))!
	count := stream_segment_count(manifest)!
	assert count == 20
	init := stream_init(os.read_bytes(os.join_path(folder, 'init.mp4'))!)!
	mut continuous := media.new_aac_decoder(init.tracks[1])!
	mut oracle := os.create(os.join_path(folder, 'expected.pcm'))!
	defer { oracle.close() }
	epoch := &StreamEpoch{
		value: 3
	}
	for i in 0 .. count {
		bytes := os.read_bytes(os.join_path(folder, 'seg${i}.m4s'))!
		assert bytes.len <= stream_fragment_cap
		segment := decode_stream_segment(init, bytes, i, epoch, 3)!
		assert segment.number == i
		assert segment.pictures.len == stream_picture_count
		assert stream_picture_at(segment.pictures, stream_segment_ns * i + 450_000_000) == 1
		assert stream_picture_at(segment.pictures, stream_segment_ns * i + 850_000_000) == 2
		assert sha256.sum(demo_rgba(segment.pictures[1].frame)).hex() == '0acd8df2f285562fd9037686b2837d7a02bc563fc3c08325c275159bc7a3bda9'
		assert sha256.sum(demo_rgba(segment.pictures[2].frame)).hex() == '3f7aa8fadbc664f436d575c6b6513bf5dffe7dcaa3866fa39f055d2e61ab9634'
		mut cursor := 0
		for sample in media.demux_fragment(init, bytes)! {
			if sample.track_id != init.tracks[1].id || sample.dts < i * stream_segment_frames {
				continue
			}
			frame := continuous.decode(sample)!
			assert segment.pcm[cursor..cursor + frame.pcm.len] == frame.pcm
			mut le := []u8{cap: frame.pcm.len * 2}
			for value in frame.pcm {
				le << u8(value)
				le << u8(u16(value) >> 8)
			}
			oracle.write(le)!
			cursor += frame.pcm.len
		}
		assert cursor == stream_segment_frames * 2
		if i == 0 {
			if _ := decode_stream_segment(init, bytes[..bytes.len - 1], i, epoch, 3) {
				assert false, 'truncated fragment admitted'
			}
			if _ := decode_stream_segment(init, bytes, i, epoch, 2) {
				assert false, 'stale worker decoded a picture'
			}
		}
	}
}

fn test_stream_worker_generation_and_exact_pcm_seek_clock() {
	mut player := &StreamPlayer{
		port: 1
	}
	old := player.generation
	player.in_flight = true
	player.reset(stream_segment_ns, false)
	assert player.in_flight
	assert player.current == none
	assert player.next == none
	assert player.following == none
	assert player.epoch.value == player.generation
	assert player.epoch.value != old
	player.ready <- StreamResult{
		generation: old
		index:      StreamIndex{
			count: 20
		}
	}
	// Prevent a new real socket from opening in the test.
	player.failure = 'test'
	player.poll(0, 100, false)
	assert !player.in_flight
	assert player.index.count == 0

	mut queue := new_stream_audio_queue()
	// 48 kHz has a fractional nanosecond at frame 1. Compute the absolute
	// frame before conversion so exact boundaries are representable.
	assert queue.enqueue([]i16{len: 4}, 0)
	queue.set_running(true)
	mut output := [4]f32{}
	assert queue.fill(&output[0], 2, 2) == 2
	player.device = true
	player.queue = queue
	player.start_frame = stream_segment_frames - 2
	assert player.position(0) == stream_segment_ns
}

fn test_stream_presentation_overwrites_reused_rgba() {
	mut rgba := []u8{len: 16, init: 255}
	storage := rgba.data
	for luminance in [u8(16), 235] {
		frame := media.VideoFrame{
			width:  2
			height: 2
			y:      [luminance, luminance, luminance, luminance]
			cb:     [u8(128)]
			cr:     [u8(128)]
		}
		fill_demo_rgba(frame, mut rgba)
		gray := if luminance == 16 { u8(0) } else { u8(255) }
		assert rgba.data == storage
		for offset := 0; offset < rgba.len; offset += 4 {
			assert rgba[offset..offset + 4] == [gray, gray, gray, 255]
		}
	}
}
