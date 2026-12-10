module niconico

import net.urllib

const ffmpeg_playlist_error = 'FFmpeg の試験再生で未対応の HLS プレイリストです。'

fn (mut relay StreamRelay) rewrite_ffmpeg_playlist(text string, base urllib.URL) !string {
	if text.len > max_playlist || !text.starts_with('#EXTM3U\n') && !text.starts_with('#EXTM3U\r\n') {
		return error(ffmpeg_playlist_error)
	}
	mut output := ['#EXTM3U']
	mut master := false
	mut ended := false
	for row in text.split_into_lines()[1..] {
		line := row.trim_space()
		if line.len > 12_000 || line.bytes().any(it < 32 || it == 127) {
			return error(ffmpeg_playlist_error)
		}
		if line == '' { continue }
		if !line.starts_with('#') {
			output << relay.assign(base, line)!
			continue
		}
		tag, value := line.split_once(':') or { line, '' }
		match tag {
			'#EXT-X-STREAM-INF', '#EXT-X-MEDIA', '#EXT-X-MAP' {
				master = master || tag != '#EXT-X-MAP'
				output << tag + ':' + relay.ffmpeg_attributes(base, value, tag != '#EXT-X-STREAM-INF')!
			}
			'#EXTINF' {
				duration := value.all_before(',')
				if duration == '' || !duration.bytes().all((it >= `0` && it <= `9`) || it == `.`) {
					return error(ffmpeg_playlist_error)
				}
				output << '#EXTINF:' + duration + ','
			}
			'#EXT-X-ENDLIST' {
				ended = true
				output << '#EXT-X-ENDLIST'
			}
			'#EXT-X-VERSION', '#EXT-X-TARGETDURATION', '#EXT-X-MEDIA-SEQUENCE',
			'#EXT-X-PLAYLIST-TYPE', '#EXT-X-INDEPENDENT-SEGMENTS', '#EXT-X-BYTERANGE' {
				output << line
			}
			'#EXT-X-KEY' {
				if value != 'METHOD=NONE' { return error(ffmpeg_playlist_error) }
				output << line
			}
			else {
				if line.starts_with('#EXT') { return error(ffmpeg_playlist_error) }
			}
		}
	}
	if !master && !ended { return error(ffmpeg_playlist_error) }
	return output.join('\n') + '\n'
}

fn (mut relay StreamRelay) ffmpeg_attributes(base urllib.URL, value string, needs_uri bool) !string {
	mut rest := value
	mut attrs := []string{}
	mut names := map[string]bool{}
	for rest != '' {
		name, fields := rest.split_once('=') or { return error(ffmpeg_playlist_error) }
		if name == '' || name in names || !name.bytes().all((it >= `A` && it <= `Z`)
			|| (it >= `0` && it <= `9`) || it == `-`) {
			return error(ffmpeg_playlist_error)
		}
		names[name] = true
		quoted := fields.starts_with('"')
		mut item := ''
		if quoted {
			i := fields[1..].index('"') or { return error(ffmpeg_playlist_error) }
			item = fields[1..i + 1]
			rest = fields[i + 2..]
		} else {
			item = fields.all_before(',')
			rest = fields[item.len..]
			if item == '' || item.contains_any(' "=') { return error(ffmpeg_playlist_error) }
		}
		if rest != '' {
			if !rest.starts_with(',') || rest.len == 1 { return error(ffmpeg_playlist_error) }
			rest = rest[1..]
		}
		if name == 'URI' {
			if !needs_uri || !quoted || item == '' { return error(ffmpeg_playlist_error) }
			item = relay.assign(base, item)!
		}
		attrs << if quoted { '${name}="${item}"' } else { '${name}=${item}' }
	}
	if needs_uri != ('URI' in names) { return error(ffmpeg_playlist_error) }
	return attrs.join(',')
}
