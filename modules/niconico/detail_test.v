module niconico

import net.http

const detail_fixture = '<?xml version="1.0" encoding="UTF-8"?>
<nicovideo_thumb_response status="ok">
<thumb>
  <video_id>sm987650011</video_id>
  <title>合成 &amp; 動画</title>
  <description><![CDATA[合成の概要 <br> テキスト]]></description>
  <first_retrieve>2025-01-02T03:04:05+09:00</first_retrieve>
  <thumbnail_url>http://nicovideo.cdn.nimg.jp/thumbnails/987650011/post</thumbnail_url>
  <length>1:02:03</length><view_counter>5000000000</view_counter>
  <comment_num>0</comment_num><mylist_counter>4</mylist_counter>
  <tags domain="en"><tag>Other locale</tag></tags>
  <tags domain="jp"><tag>合成タグ</tag><tag>空白 のあるタグ</tag><tag>合成タグ</tag></tags>
  <user_id>987650099</user_id><user_nickname>合成投稿者</user_nickname>
</thumb>
</nicovideo_thumb_response>'

fn test_video_detail_xml_fetch_and_parse() {
	c := Client{
		fetch: fn (config http.FetchConfig) !http.Response {
			assert config.url == 'https://ext.nicovideo.jp/api/getthumbinfo/sm987650011'
			assert config.header.get_custom('X-Frontend-Id') == none
			assert (config.header.get(.accept) or { '' }) == '*/*'
			return http.Response{ status_code: 200, body: detail_fixture }
		}
	}
	v := c.video_detail('sm987650011')!
	assert v.id == 'sm987650011'
	assert v.title == '合成 & 動画'
	assert v.description == '合成の概要 <br> テキスト'
	assert v.thumbnail_url.starts_with('https://nicovideo.cdn.nimg.jp/thumbnails/')
	assert v.posted_at == '2025-01-02T03:04:05+09:00'
	assert v.duration_seconds? == 3723
	assert v.views? == 5_000_000_000
	assert v.comments? == 0
	assert v.tags? == ['合成タグ', '空白 のあるタグ']
	assert v.publisher?.name == '合成投稿者'
}

fn test_video_detail_refuses_unavailable_or_unexpected_response() {
	for body in [detail_fixture.replace('sm987650011', 'sm987650012'), '<html />',
		'<!DOCTYPE nicovideo_thumb_response [<!ENTITY synthetic "fixture">]>' + detail_fixture] {
		if _ := parse_video_detail(body, 'sm987650011') {
			assert false
		} else {
			assert err is ServiceError && err.kind == .invalid_response
		}
	}
	if _ := parse_video_detail('<nicovideo_thumb_response status="fail"><error><code>DELETED</code><description>fixture-sensitive-body</description></error></nicovideo_thumb_response>',
		'sm987650011') {
		assert false
	} else {
		assert err is ServiceError && err.kind == .unavailable
		assert !err.msg().contains('fixture')
	}
}
