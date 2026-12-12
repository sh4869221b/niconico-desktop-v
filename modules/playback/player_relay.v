module playback

const player_relay_prefix = 'http://127.0.0.1:'

fn validate_player_relay(url string) ! {
	if url.starts_with(player_relay_prefix) && url.len <= 80 {
		parts := url[player_relay_prefix.len..].split('/')
		if parts.len == 3 && parts[0].len in 1 .. 6 && parts[1].len == 48
			&& parts[2] == '0.m3u8' {
			for digit in parts[0] {
				if digit < `0` || digit > `9` { return error('無効なローカル配信中継です。') }
			}
			for digit in parts[1] {
				if (digit < `0` || digit > `9`) && (digit < `a` || digit > `f`) {
					return error('無効なローカル配信中継です。')
				}
			}
			if parts[0].int() in 1 .. 65_536 { return }
		}
	}
	return error('無効なローカル配信中継です。')
}
