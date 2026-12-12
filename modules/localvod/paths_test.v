module localvod

fn test_relative_hls_names() ! {
	assert resolve('video/rendition.m3u8', 'parts/vid-001.m4s', '.m4s')! == 'video/parts/vid-001.m4s'
	assert resolve('master.m3u8', 'audio/sub/audio.m3u8', '.m3u8')! == 'audio/sub/audio.m3u8'
	for name in ['', '/init.mp4', '../init.mp4', './init.mp4', 'a/../init.mp4', 'a//init.mp4',
		'https://example.invalid/init.mp4', 'file:///tmp/init.mp4', 'C:/init.mp4', 'a\\init.mp4',
		'%2e%2e/init.mp4', 'init?x.mp4', 'init#x.mp4', 'a /init.mp4', 'a/\u0000/init.mp4', 'next.ts'] {
		if _ := resolve('lanes/video.m3u8', name, '.mp4') {
			assert false, name
		}
	}
}

fn test_absolute_master_name() ! {
	root, master := master_path('/tmp/合成 folder/masters.clip.m3u8')!
	assert root == '/tmp/合成 folder'
	assert master == 'masters.clip.m3u8'
	for path in ['master.m3u8', '/tmp/../master.m3u8', '//tmp/master.m3u8', '/tmp/master.m3u8/',
		'/tmp/master.mpd', 'file:///tmp/master.m3u8'] {
		if _, _ := master_path(path) {
			assert false, path
		}
	}
}

fn test_unsupported_platform_has_no_local_file_backend() {
	$if !linux && !(windows && amd64) {
		assert !supported()
		if _ := open('/tmp/master.m3u8') {
			assert false
		}
	}
}
