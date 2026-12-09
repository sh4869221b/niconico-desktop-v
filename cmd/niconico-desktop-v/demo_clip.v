module main

import media

$if demo_360p ? || demo_native_preview ? || demo_multiref ? || demo_fourref ? || demo_b_preview ?
	|| demo_reference_b ? || demo_earlier_b ? {
	const demo_width = 640
	const demo_height = 360
} $else {
	const demo_width = 64
	const demo_height = 48
}

const ns_per_second = i64(1_000_000_000)
const demo_max_pictures = 128
const demo_max_seconds = 8
const demo_max_pcm_samples = demo_max_seconds * 48000 * 2
const demo_max_tick = i64(0x7fff_ffff_ffff_ffff)
// Each converted timestamp stays in half the signed range so a shared origin
// can be subtracted even when a composition offset creates a negative PTS.
const demo_clock_seconds = (demo_max_tick / 2) / ns_per_second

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
	$if demo_earlier_b ? {
		return demo_earlier_b_assets(rate)
	}
	$if demo_reference_b ? {
		return demo_reference_b_assets(rate)
	}
	$if demo_b_preview ? {
		return demo_b_preview_assets(rate)
	}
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

$if demo_earlier_b ? {
	fn demo_earlier_b_assets(rate DemoRate) DemoAssets {
		return match rate {
			.hz44100 {
				fragment := $embed_file('fixtures/earlier-b/44100/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/earlier-b/44100/clip.m3u8').to_string()
					init:      $embed_file('fixtures/earlier-b/44100/init.mp4').to_bytes()
					fragments: [fragment]
				}
			}
			.hz48000 {
				fragment := $embed_file('fixtures/earlier-b/48000/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/earlier-b/48000/clip.m3u8').to_string()
					init:      $embed_file('fixtures/earlier-b/48000/init.mp4').to_bytes()
					fragments: [fragment]
				}
			}
		}
	}
}

$if demo_reference_b ? {
	fn demo_reference_b_assets(rate DemoRate) DemoAssets {
		return match rate {
			.hz44100 {
				fragment := $embed_file('fixtures/reference-b/44100/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/reference-b/44100/clip.m3u8').to_string()
					init:      $embed_file('fixtures/reference-b/44100/init.mp4').to_bytes()
					fragments: [fragment]
				}
			}
			.hz48000 {
				fragment := $embed_file('fixtures/reference-b/48000/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/reference-b/48000/clip.m3u8').to_string()
					init:      $embed_file('fixtures/reference-b/48000/init.mp4').to_bytes()
					fragments: [fragment]
				}
			}
		}
	}
}

$if demo_b_preview ? {
	fn demo_b_preview_assets(rate DemoRate) DemoAssets {
		return match rate {
			.hz44100 {
				fragment := $embed_file('fixtures/b-preview/44100/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/b-preview/44100/clip.m3u8').to_string()
					init:      $embed_file('fixtures/b-preview/44100/init.mp4').to_bytes()
					fragments: [fragment]
				}
			}
			.hz48000 {
				fragment := $embed_file('fixtures/b-preview/48000/seg0.m4s').to_bytes()
				DemoAssets{
					playlist:  $embed_file('fixtures/b-preview/48000/clip.m3u8').to_string()
					init:      $embed_file('fixtures/b-preview/48000/init.mp4').to_bytes()
					fragments: [fragment]
				}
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

struct DemoTrackClock {
mut:
	next_dts i64 = -1
}

fn (mut clock DemoTrackClock) accept(sample media.Sample) ! {
	if sample.dts < 0 || sample.duration == 0
		|| sample.dts > demo_max_tick - sample.duration
		|| (clock.next_dts >= 0 && sample.dts != clock.next_dts) {
		return error('unexpected demo decode timeline')
	}
	clock.next_dts = sample.dts + sample.duration
}

fn demo_sample_times(sample media.Sample) !(i64, i64) {
	if sample.timescale == 0 || sample.duration == 0 || sample.pts > demo_max_tick - sample.duration {
		return error('invalid demo presentation timestamp')
	}
	last_tick := sample.pts + sample.duration
	if sample.pts / sample.timescale <= -demo_clock_seconds
		|| last_tick / sample.timescale >= demo_clock_seconds {
		return error('demo presentation timestamp exceeds clock range')
	}
	start := presentation_ns(sample.pts, sample.timescale)
	end := presentation_ns(last_tick, sample.timescale)
	if end <= start {
		return error('invalid demo presentation interval')
	}
	return start, end
}

// Frame conversion completes in decode order. Only the finished display
// list is sorted, so a delayed B never enters the reference decode path early.
fn order_demo_pictures(mut pictures []DemoPicture) ! {
	pictures.sort(a.pts_ns < b.pts_ns)
	for index in 1 .. pictures.len {
		if pictures[index].pts_ns < pictures[index - 1].end_ns {
			return error('overlapping demo presentation intervals')
		}
	}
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
	mut video_clock := DemoTrackClock{}
	mut audio_clock := DemoTrackClock{}
	mut pictures := []DemoPicture{}
	mut pcm := []i16{}
	mut audio_ns := i64(0)
	mut audio_end_ns := i64(0)
	mut next_audio_pts := i64(0)
	for index, segment in playlist.segments {
		if segment.init_uri != 'init.mp4' || segment.uri != 'seg${index}.m4s'
			|| segment.discontinuity {
			return error('unsupported demo segment')
		}
		for sample in media.demux_fragment(init, assets.fragments[index])! {
			start_ns, end_ns := demo_sample_times(sample)!
			if sample.track_id == video.id {
				video_clock.accept(sample)!
				if pictures.len == demo_max_pictures {
					return error('demo picture budget exceeded')
				}
				frame := if stateful {
					avc.decode(sample)!
				} else {
					media.decode_avc(video, sample)!
				}
				if frame.width != demo_width || frame.height != demo_height {
					return error('unexpected demo frame size')
				}
				pictures << DemoPicture{
					pts_ns: start_ns
					end_ns: end_ns
					rgba:   demo_rgba(frame)
				}
			} else if sample.track_id == audio.id {
				audio_clock.accept(sample)!
				if sample.duration > u32((demo_max_pcm_samples - pcm.len) / 2) {
					return error('demo PCM budget exceeded')
				}
				if pcm.len == 0 {
					audio_ns = start_ns
				} else if sample.pts != next_audio_pts {
					return error('unexpected demo audio timing')
				}
				decoded := aac.decode(sample)!
				if decoded.channels != 2 || decoded.sample_rate != int(audio.timescale)
					|| sample.duration > u32(decoded.pcm.len / 2) {
					return error('unexpected demo audio timing')
				}
				// MP4 durations are in frames; interleaved PCM contains two samples per frame.
				pcm << decoded.pcm[..int(sample.duration) * 2]
				next_audio_pts = sample.pts + sample.duration
				audio_end_ns = end_ns
			}
		}
	}
	if pictures.len == 0 || pcm.len == 0 {
		return error('empty demo clip')
	}
	order_demo_pictures(mut pictures)!
	origin := if pictures[0].pts_ns < audio_ns { pictures[0].pts_ns } else { audio_ns }
	end := if pictures.last().end_ns > audio_end_ns { pictures.last().end_ns } else { audio_end_ns }
	if end - origin > demo_max_seconds * ns_per_second {
		return error('demo duration exceeds playback budget')
	}
	for mut picture in pictures {
		picture.pts_ns -= origin
		picture.end_ns -= origin
	}
	return DemoClip{
		pictures:    pictures
		pcm:         pcm
		sample_rate: int(audio.timescale)
		channels:    2
		audio_ns:    audio_ns - origin
		duration_ns: end - origin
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
	fill_demo_rgba(frame, mut pixels)
	return pixels
}

// The caller owns an exact-size buffer with alpha already set to 255.
fn fill_demo_rgba(frame media.VideoFrame, mut pixels []u8) {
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
