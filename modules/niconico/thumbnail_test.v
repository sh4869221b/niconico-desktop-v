module niconico

import net.http

const test_art_url = 'https://nicovideo.cdn.nimg.jp/thumbnails/synthetic.png'
const test_png_prefix = [u8(137), 80, 78, 71, 13, 10, 26, 10]

fn test_thumbnail_request_stays_anonymous_and_bounded() {
	client := Client{
		fetch: fn (config http.FetchConfig) !http.Response {
			assert config.url == test_art_url
			assert config.method == .get && config.validate && !config.allow_redirect
			assert config.stop_receiving_limit == thumb_limit + header_limit
			assert !config.header.contains(.cookie) && !config.header.contains(.authorization)
			return http.Response{
				status_code: 200
				header:      http.new_header(key: .content_type, value: 'image/png')
				body:        test_png_prefix.bytestr()
			}
		}
	}
	assert client.fetch_thumbnail(test_art_url)! == test_png_prefix
	client.fetch_thumbnail('https://example.invalid/thumbnails/synthetic.png') or {
		assert err is ServiceError && err.kind == .invalid_input
		return
	}
	assert false
}

fn test_thumbnail_rejects_wrong_type_and_oversized_body() {
	for mime in ['image/webp', 'image/jpeg', 'image/png'] {
		client := Client{
			fetch: fn [mime] (_ http.FetchConfig) !http.Response {
				mut bytes := test_png_prefix.clone()
				if mime == 'image/png' {
					bytes << []u8{len: thumb_limit}
				}
				return http.Response{
					status_code: 200
					header:      http.new_header(key: .content_type, value: mime)
					body:        bytes.bytestr()
				}
			}
		}
		client.fetch_thumbnail(test_art_url) or {
			assert err is ServiceError && err.kind == .invalid_response
			continue
		}
		assert false
	}
}
