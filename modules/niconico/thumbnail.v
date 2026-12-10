module niconico

import net.http
import time

const thumb_limit = 384 * 1024

// Fetches only artwork already admitted by the metadata CDN policy.
pub fn (c Client) fetch_thumbnail(raw string) ![]u8 {
	url := thumbnail_url(raw)
	if url == '' {
		return ServiceError{ kind: .invalid_input }
	}
	mut header := http.Header{}
	header.add(.accept, 'image/jpeg, image/png')
	header.add(.accept_encoding, 'identity')
	response := c.fetch(http.FetchConfig{
		method:               .get
		url:                  url
		header:               header
		user_agent:           app_name
		validate:             true
		allow_redirect:       false
		read_timeout:         5 * time.second
		write_timeout:        5 * time.second
		stop_receiving_limit: thumb_limit + header_limit
	})!
	if response.status_code != 200 {
		return status_error(response.status_code)
	}
	kind := (response.header.get(.content_type) or { '' }).all_before(';').trim_space().to_lower()
	bytes := response.body.bytes()
	png := bytes.len >= 8 && bytes[..8] == [u8(137), 80, 78, 71, 13, 10, 26, 10]
	jpeg := bytes.len >= 3 && bytes[..3] == [u8(255), 216, 255]
	if bytes.len > thumb_limit || !((kind == 'image/png' && png) || (kind == 'image/jpeg' && jpeg)) {
		return ServiceError{ kind: .invalid_response }
	}
	return bytes
}
