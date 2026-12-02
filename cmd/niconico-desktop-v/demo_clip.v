module main

import media

$if demo_360p ? || demo_native_preview ? || demo_multiref ? || demo_fourref ? {
	const demo_width = 640
	const demo_height = 360
} $else {
	const demo_width = 64
	const demo_height = 48
}

const ns_per_second = i64(1_000_000_000)

enum DemoRate {
	hz44100
	hz48000
}

struct DemoAssets {
	playlist  string
	init      []u8
	fragments [][]u8
}

fn demo_assets(rate DemoRate) DemoAssets {
	$if demo_fourref ? {
		return demo_fourref_assets(rate)
	}
	$if demo_multiref ? {
		return demo_multiref_assets(rate)
	}
	$if demo_native_preview ? {
		return demo_native_preview_assets(rate)
	}
	$if demo_360p ? {
		return demo_360p_assets(rate)
	}
	return match rate {
		.hz44100 {
			DemoAssets{
				playlist:  $embed_file('fixtures/44100/clip.m3u8').to_string()
				init:      $embed_file('fixtures/44100/init.mp4').to_bytes()
				fragments: [
					$embed_file('fixtures/44100/seg0.m4s').to_bytes(),
					$embed_file('fixtures/44100/seg1.m4s').to_bytes(),
					$embed_file('fixtures/44100/seg2.m4s').to_bytes(),
				]
			}
		}
		.hz48000 {
			DemoAssets{
				playlist:  $embed_file('fixtures/48000/clip.m3u8').to_string()
				init:      $embed_file('fixtures/48000/init.mp4').to_bytes()
				fragments: [
					$embed_file('fixtures/48000/seg0.m4s').to_bytes(),
					$embed_file('fixtures/48000/seg1.m4s').to_bytes(),
					$embed_file('fixtures/48000/seg2.m4s').to_bytes(),
				]
			}
		}
	}
}

$if demo_fourref ? {
	fn demo_fourref_assets(rate DemoRate) DemoAssets {
		return match rate {
			.hz44100 {
				fragment := $embed_file('fixtures/fourref/44100/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/fourref/44100/clip.m3u8').to_string()
					init:      $embed_file('fixtures/fourref/44100/init.mp4').to_bytes()
					fragments: [fragment]
				}
			}
			.hz48000 {
				fragment := $embed_file('fixtures/fourref/48000/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/fourref/48000/clip.m3u8').to_string()
					init:      $embed_file('fixtures/fourref/48000/init.mp4').to_bytes()
					fragments: [fragment]
				}
			}
		}
	}
}

$if demo_multiref ? {
	fn demo_multiref_assets(rate DemoRate) DemoAssets {
		return match rate {
			.hz44100 {
				fragment := $embed_file('fixtures/multiref/44100/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/multiref/44100/clip.m3u8').to_string()
					init:      $embed_file('fixtures/multiref/44100/init.mp4').to_bytes()
					fragments: [fragment]
				}
			}
			.hz48000 {
				fragment := $embed_file('fixtures/multiref/48000/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/multiref/48000/clip.m3u8').to_string()
					init:      $embed_file('fixtures/multiref/48000/init.mp4').to_bytes()
					fragments: [fragment]
				}
			}
		}
	}
}

$if demo_native_preview ? {
	fn demo_native_preview_assets(rate DemoRate) DemoAssets {
		return match rate {
			.hz44100 {
				fragment := $embed_file('fixtures/native-preview/44100/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/native-preview/44100/clip.m3u8').to_string()
					init:      $embed_file('fixtures/native-preview/44100/init.mp4').to_bytes()
					fragments: [fragment]
				}
			}
			.hz48000 {
				fragment := $embed_file('fixtures/native-preview/48000/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/native-preview/48000/clip.m3u8').to_string()
					init:      $embed_file('fixtures/native-preview/48000/init.mp4').to_bytes()
					fragments: [fragment]
				}
			}
		}
	}
}

$if demo_360p ? {
	fn demo_360p_assets(rate DemoRate) DemoAssets {
		return match rate {
			.hz44100 {
				fragment := $embed_file('fixtures/cabac360p/44100/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/cabac360p/44100/clip.m3u8').to_string()
					init:      $embed_file('fixtures/cabac360p/44100/init.mp4').to_bytes()
					fragments: [fragment]
				}
			}
			.hz48000 {
				fragment := $embed_file('fixtures/cabac360p/48000/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/cabac360p/48000/clip.m3u8').to_string()
					init:      $embed_file('fixtures/cabac360p/48000/init.mp4').to_bytes()
					fragments: [fragment]
				}
			}
		}
	}
}

struct DemoPicture {
mut:
	pts_ns i64
	end_ns i64
	rgba   []u8
}

struct DemoClip {
	pictures    []DemoPicture
	pcm         []i16
	sample_rate int
	channels    int
	audio_ns    i64
	duration_ns i64
}

// Convert each original timestamp independently to avoid accumulating rounding error.
fn presentation_ns(ticks i64, timescale u32) i64 {
	scale := i64(timescale)
	return (ticks / scale) * ns_per_second + (ticks % scale) * ns_per_second / scale
}

fn decode_demo_clip(rate DemoRate) !DemoClip {
	assets := demo_assets(rate)
	playlist := media.parse_playlist(assets.playlist)!
	if playlist.kind != .media || !playlist.end_list
		|| playlist.segments.len != assets.fragments.len {
		return error('invalid demo playlist')
	}
	init := media.parse_init(assets.init)!
	if init.tracks.len != 2 || init.tracks[0].codec != .avc || init.tracks[1].codec != .aac {
		return error('invalid demo tracks')
	}
	video, audio := init.tracks[0], init.tracks[1]
	mut avc := media.AvcDecoder{}
	mut stateful := false
	// The existing all-IDR Baseline fixtures may use a different POC layout.
	// Select the decoder once per track, before processing any access unit.
	if sequence := media.new_avc_decoder(video) {
		avc = sequence
		stateful = true
	}
	mut aac := media.new_aac_decoder(audio)!
	mut pictures := []DemoPicture{}
	mut pcm := []i16{}
	mut first_audio_pts := i64(0)
	mut channels := 0
	for index, segment in playlist.segments {
		if segment.init_uri != 'init.mp4' || segment.uri != 'seg${index}.m4s'
			|| segment.discontinuity {
			return error('unsupported demo segment')
		}
		for sample in media.demux_fragment(init, assets.fragments[index])! {
			if sample.track_id == video.id {
				frame := if stateful {
					avc.decode(sample)!
				} else {
					media.decode_avc(video, sample)!
				}
				if frame.width != demo_width || frame.height != demo_height {
					return error('unexpected demo frame size')
				}
				pictures << DemoPicture{
					pts_ns: presentation_ns(frame.pts, frame.timescale)
					end_ns: presentation_ns(frame.pts + sample.duration, frame.timescale)
					rgba:   demo_rgba(frame)
				}
			} else if sample.track_id == audio.id {
				decoded := aac.decode(sample)!
				if pcm.len == 0 {
					first_audio_pts = sample.pts
					channels = decoded.channels
				}
				if channels != 2 || decoded.channels != channels
					|| decoded.sample_rate != int(audio.timescale)
					|| sample.pts != first_audio_pts + pcm.len / channels || sample.duration == 0
					|| sample.duration > u32(decoded.pcm.len / channels) {
					return error('unexpected demo audio timing')
				}
				// MP4 durations are in frames; interleaved PCM contains two samples per frame.
				pcm << decoded.pcm[..int(sample.duration) * channels]
			}
		}
	}
	if pictures.len == 0 || pcm.len == 0 {
		return error('empty demo clip')
	}
	pictures.sort(a.pts_ns < b.pts_ns)
	audio_ns := presentation_ns(first_audio_pts, audio.timescale)
	origin := if pictures[0].pts_ns < audio_ns { pictures[0].pts_ns } else { audio_ns }
	for mut picture in pictures {
		picture.pts_ns -= origin
		picture.end_ns -= origin
	}
	audio_end := presentation_ns(first_audio_pts + pcm.len / channels, audio.timescale) - origin
	video_end := pictures.last().end_ns
	return DemoClip{
		pictures:    pictures
		pcm:         pcm
		sample_rate: int(audio.timescale)
		channels:    channels
		audio_ns:    audio_ns - origin
		duration_ns: if video_end > audio_end { video_end } else { audio_end }
	}
}

fn display_index(pictures []DemoPicture, elapsed_ns i64, previous int) int {
	mut index := previous
	for index + 1 < pictures.len && pictures[index + 1].pts_ns <= elapsed_ns {
		index++
	}
	return index
}

// The fixture generator writes limited-range BT.601 Y′CbCr 4:2:0.
fn demo_rgba(frame media.VideoFrame) []u8 {
	mut pixels := []u8{len: frame.width * frame.height * 4, init: 255}
	for y in 0 .. frame.height {
		for x in 0 .. frame.width {
			luma := y * frame.width + x
			chroma := (y / 2) * (frame.width / 2) + x / 2
			gray := 298 * (int(frame.y[luma]) - 16)
			cb := int(frame.cb[chroma]) - 128
			cr := int(frame.cr[chroma]) - 128
			pixels[luma * 4] = byte_color((gray + 409 * cr + 128) >> 8)
			pixels[luma * 4 + 1] = byte_color((gray - 100 * cb - 208 * cr + 128) >> 8)
			pixels[luma * 4 + 2] = byte_color((gray + 516 * cb + 128) >> 8)
		}
	}
	return pixels
}

fn byte_color(value int) u8 {
	return if value < 0 {
		u8(0)
	} else if value > 255 {
		u8(255)
	} else {
		u8(value)
	}
}
