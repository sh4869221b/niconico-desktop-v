module media

fn test_local_hls_preserves_separate_clear_vod_metadata() ! {
	master := '#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Local",URI="a/main.m3u8",DEFAULT=YES\n#EXT-X-STREAM-INF:BANDWIDTH=200000,RESOLUTION=640x360,AUDIO="audio"\nv/main.m3u8\n'
	parsed := parse_local_split_vod_playlist(master)!
	assert select_split_vod(parsed, 0, 'Local')! == SplitVodSelection{'v/main.m3u8', 'a/main.m3u8'}
	lane := '#EXTM3U\r\n#EXT-X-PLAYLIST-TYPE:VOD\r\n#EXT-X-TARGETDURATION:2\r\n#EXT-X-MAP:URI="init.mp4"\r\n#EXTINF:1.6,\r\npiece.m4s\r\n#EXT-X-ENDLIST\r\n'
	assert split_vod_init_uri(parse_local_split_vod_playlist(lane)!)! == 'init.mp4'
}

fn test_local_hls_rejects_protection_and_ignored_directives() {
	base := '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:1.6,\npiece.m4s\n#EXT-X-ENDLIST\n'
	for bad in [
		base + '#EXTINF:1.6,\nlate.m4s\n',
		base.replace('#EXTINF:', '#EXT-X-KEY:METHOD=AES-128,URI="key"\n#EXTINF:'),
		base.replace('#EXTINF:', '#EXT-X-DISCONTINUITY\n#EXTINF:'),
		base.replace('#EXTINF:', '#EXT-X-PLAYLIST-TYPE:EVENT\n#EXTINF:'),
		base.replace('#EXTINF:', '#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI="key"\n#EXTINF:'),
		base.replace('#EXTINF:', '#EXT-X-PRIVATE-STREAM:URI="remote"\n#EXTINF:'),
		base.replace('#EXTINF:', '#EXT-X-MAP:URI="other.mp4"\n#EXTINF:'),
		base.replace('URI="init.mp4"', 'URI="init.mp4",EXTRA="remote"'),
	] {
		if _ := parse_local_split_vod_playlist(bad) {
			assert false, bad
		}
	}
}
