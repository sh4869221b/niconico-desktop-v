module main

import crypto.sha256
import media

const split_seek_fixture_origin = i64(118400)

// The positions are derived from verify_seek.py's synthetic fixture.
struct SplitSeekFixturePoint {
	label         string
	sample        i64
	first_picture i64
	audio_segment int
	first_pcm     int
}

const split_seek_points = [
	SplitSeekFixturePoint{'IDR 0.800 秒', 156800, 156800, 1, 512},
	SplitSeekFixturePoint{'B 0.833 秒', 158400, 158400, 1, 960},
	SplitSeekFixturePoint{'AAC 境界 −1サンプル', 169599, 169600, 1, 1},
	SplitSeekFixturePoint{'AAC 断片先頭', 169600, 169600, 2, 1024},
	SplitSeekFixturePoint{'AAC 境界 +1サンプル', 169601, 171200, 2, 1023},
]

const split_seek_fixture_hashes = {
	'audio-init.mp4': '92932bc6cf7db0eda6d9b77904f20e6d1fcd5b338a082a566729552e64bcb964'
	'audio.m3u8':     '6bf3204eac5b6ad640f66a87e2891e65e87b6b1f460f24759fafe19a165b8322'
	'audio0.m4s':     '5aa30c226260025e8fd68dacce196243d81a3dc4a82ebf9360e7ac64b3ba929e'
	'audio1.m4s':     'd1a3023aa98c997eb896b2906078a69dbb31f850421405df758e824bcf7ac727'
	'audio2.m4s':     'da5103aaa48c0cb595402c8e2b03a73f452503720c7902670316fbc2554e28e6'
	'master.m3u8':    'ced0136ae4f8ecb98d9c11b7169a1cba355582d84a09b7e360bf198dfca58ba8'
	'video-init.mp4': '1811112a2a87cd6d2df038f8d4c6c32b84b225ed6fcc794fa8ca03e4d00d88a1'
	'video.m3u8':     '89f36db17943403d3d8e9ebed7f101809cbf88153a8bbccdcf221b8ec1fe17b2'
	'video0.m4s':     '5b94a5925c8d7b10b3ab9c9651d045d2a9217c470b807ca2ba15f7a9175621e7'
	'video1.m4s':     'f5fb8a8e85a84aa3506fa89e5e716a8537790ab6653ec21178a13d56123151b9'
}

fn verify_split_seek_fixture(path string, data []u8) ! {
	if sha256.sum(data).hex() != split_seek_fixture_hashes[path] {
		return error('検証済みシーク素材と一致しません (${path})')
	}
}

fn (point SplitSeekFixturePoint) media_point(generation u64) media.VodSeekPoint {
	return media.VodSeekPoint{
		target:        media.VodTime{point.sample, stream_rate}
		video_segment: 1
		audio_segment: point.audio_segment
		generation:    generation
	}
}
