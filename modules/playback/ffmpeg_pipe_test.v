module playback

import os

fn test_ffmpeg_stream_headers_and_split_audio_block() {
	// Segment/Cluster headers can be split by platform pipe reads. The
	// value is an ordinary audio SimpleBlock with one stereo PCM frame.
	data := [u8(0x18), 0x53, 0x80, 0x67, 0xff, 0x1f, 0x43, 0xb6, 0x75, 0xff, 0xe7, 0x81, 0x7b,
		0xa3, 0x88, 0x82, 0x00, 0x02, 0x00, 1, 2, 3, 4]
	for split in 1 .. data.len {
		mut parser := FFmpegPipe{}
		parser.append(data[..split])!
		assert parser.take()!.lane == 0
		parser.append(data[split..])!
		sample := parser.take()!
		assert sample.lane == 2
		assert sample.ms == 125
		assert sample.data == [u8(1), 2, 3, 4]
		assert parser.take()!.lane == 0
	}
}

fn test_ffmpeg_native_mux_output_when_supplied() {
	path := os.getenv('NICO_FFMPEG_PIPE_FIXTURE')
	if path == '' { return }
	video, audio := read_ffmpeg_pipe_fixture(path)!
	assert video == [i64(0), 100, 200, 300, 400]
	assert audio > 12_000 && audio < 15_000
}

fn test_ffmpeg_native_mux_long_input_when_supplied() {
	path := os.getenv('NICO_FFMPEG_LONG_PIPE_FIXTURE')
	if path == '' { return }
	video, audio := read_ffmpeg_pipe_fixture(path)!
	assert video.len == 550
	assert video[0] == 0
	assert video.last() == 21960
	assert audio >= 22 * 48000
	assert audio <= 22 * 48000 + 4096
}

fn read_ffmpeg_pipe_fixture(path string) !([]i64, i64) {
	mut tap := os.open(path)!
	defer { tap.close() }
	mut buf := []u8{len: 7233}
	mut parser := FFmpegPipe{}
	mut video := []i64{}
	mut audio := i64(0)
	for {
		size := tap.read(mut buf) or { break }
		if size == 0 { break }
		parser.append(buf[..size])!
		for {
			item := parser.take()!
			if item.lane == 0 { break }
			if item.lane == 1 {
				video << item.ms
			} else {
				audio += item.data.len / 4
			}
		}
	}
	assert parser.at == parser.data.len
	return video, audio
}
