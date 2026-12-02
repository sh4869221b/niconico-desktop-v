module main

fn test_player_demo_decodes_one_gray_frame_and_silence() ! {
	frame, audio := decode_player_demo()!
	assert frame.width == 16 && frame.height == 16
	assert frame.y.len == 256 && frame.y[0] == 16 && frame.y[255] == 235
	assert frame.cb == []u8{len: 64, init: 128}
	assert frame.cr == frame.cb
	assert audio.channels == 1 && audio.sample_rate == 48000
	assert audio.pcm == []i16{len: 1024}
}

fn test_metadata_label_preserves_japanese_codepoints() {
	assert display_line('夜明けのピアノ', 72) == '夜明けのピアノ'
	assert display_line('合成動画', 3) == '合成動…'
	assert display_line('春の街\nを歩く', 20) == '春の街 を歩く'
}
