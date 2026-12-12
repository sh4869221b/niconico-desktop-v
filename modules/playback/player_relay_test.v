module playback

fn test_player_relay_accepts_only_a_catalog_loopback_capability() {
	token := 'abc123'.repeat(8)
	validate_player_relay('http://127.0.0.1:65535/${token}/0.m3u8') or { panic(err) }
	for url in [
		'https://127.0.0.1:65535/${token}/0.m3u8',
		'http://127.0.0.1:0/${token}/0.m3u8',
		'http://127.0.0.1:65536/${token}/0.m3u8',
		'http://127.0.0.1:80@example.invalid/${token}/0.m3u8',
		'http://127.0.0.1:80/${token}/0.m3u8?token=x',
		'http://127.0.0.1:80/${token}/1.m3u8',
		'http://127.0.0.1:80/${token[..47]}/0.m3u8',
	] {
		if _ := validate_player_relay(url) { assert false, url }
	}
}
