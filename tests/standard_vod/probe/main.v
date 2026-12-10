module main

import crypto.sha256
import encoding.binary
import media
import os

const max_manifest_bytes = 8 * 1024
const max_init_bytes = 64 * 1024
const max_segment_bytes = 256 * 1024
const max_probe_video_pictures = 96
const max_probe_audio_units = 150

fn check(condition bool, message string) ! {
	if !condition {
		return error(message)
	}
}

fn read_resource(root string, name string, suffix string, limit int) ![]u8 {
	check(name.len > suffix.len && name.len < 64 && name.ends_with(suffix),
		'unsupported local fixture resource name')!
	for ch in name[..name.len - suffix.len] {
		check(ch.is_alnum() || ch == `-` || ch == `_`, 'unsupported local fixture resource name')!
	}
	path := os.join_path(root, name)
	stat := os.lstat(path)!
	check(stat.get_filetype() == .regular && os.dir(os.real_path(path)) == root,
		'expected a regular local fixture resource')!
	check(stat.size > 0 && stat.size <= u64(limit), 'invalid local fixture resource size')!
	mut file := os.open(path)!
	defer { file.close() }
	data := file.read_bytes(int(stat.size) + 1)
	check(u64(data.len) == stat.size, 'local fixture resource size does not match declaration')!
	return data
}

fn read_pending_fragment(root string, stream &media.SplitVodStream, need media.VodStreamNeed) ![]u8 {
	return read_resource(root, need.segment.uri, '.m4s', stream.fragment_byte_limit(need)!)
}

fn read_playlist(root string, name string) !media.Playlist {
	bytes := read_resource(root, name, '.m3u8', max_manifest_bytes)!
	return media.parse_split_vod_playlist(bytes.bytestr())
}

fn open_lane(root string, playlist_name string, codec media.Codec) !media.SplitVodRendition {
	return open_lane_for_mode(root, playlist_name, codec, false)
}

fn open_lane_for_mode(root string, playlist_name string, codec media.Codec, linear_edit bool) !media.SplitVodRendition {
	playlist := read_playlist(root, playlist_name)!
	init_name := media.split_vod_init_uri(playlist)!
	init := read_resource(root, init_name, '.mp4', max_init_bytes)!
	if linear_edit {
		return media.new_split_vod_rendition_with_linear_edit(playlist, init, codec)
	}
	return media.new_split_vod_rendition(playlist, init, codec)
}

struct PictureDigest {
	pts  i64
	hash string
}

fn picture_digest(frame media.VideoFrame) !string {
	return picture_digest_at_size(frame, 640, 360)
}

fn picture_digest_at_size(frame media.VideoFrame, width int, height int) !string {
	size := width * height
	check(frame.width == width && frame.height == height && frame.y.len == size
		&& frame.cb.len == size / 4 && frame.cr.len == size / 4, 'unexpected AVC frame format')!
	mut digest := sha256.new()
	digest.write(frame.y)!
	digest.write(frame.cb)!
	digest.write(frame.cr)!
	return digest.sum([]u8{}).hex()
}

fn write_pcm(mut output os.File, frame media.AudioFrame, mut pcm []u8) ! {
	check(frame.timescale == 48000 && frame.sample_rate == 48000 && frame.channels == 2
		&& frame.pcm.len == 2048, 'unexpected AAC frame format')!
	write_pcm_slice(mut output, frame.pcm, mut pcm)!
}

fn write_pcm_slice(mut output os.File, samples []i16, mut pcm []u8) ! {
	for index, component in samples {
		binary.little_endian_put_u16(mut pcm[index * 2..index * 2 + 2], u16(component))
	}
	length := samples.len * 2
	written := if length == pcm.len { output.write(pcm)! } else { output.write(pcm[..length])! }
	check(written == length, 'incomplete PCM output write')!
}

fn record_packet(mut report os.File, lane string, sample media.Sample) ! {
	report.writeln('${lane},${sample.dts},${sample.pts},${sample.duration}')!
}

fn video_report(root string, output_dir string, mut rendition media.SplitVodRendition, mut report os.File) !int {
	mut output := os.create(os.join_path(output_dir, 'video.sha256'))!
	defer { output.close() }
	mut decoder := media.new_avc_decoder(rendition.track()!)!
	mut count := 0
	for {
		segment := rendition.next_segment() or { break }
		data := read_resource(root, segment.uri, '.m4s', max_segment_bytes)!
		samples := rendition.demux_next(data)!
		check(samples.len <= max_probe_video_pictures - count, 'probe picture count exceeded')!
		mut pictures := []PictureDigest{cap: samples.len}
		for sample in samples {
			record_packet(mut report, 'video', sample)!
			frame := decoder.decode(sample)!
			check(frame.pts == sample.pts && frame.timescale == sample.timescale,
				'unexpected AVC frame clock')!
			pictures << PictureDigest{frame.pts, picture_digest(frame)!}
		}
		pictures.sort(a.pts < b.pts)
		for picture in pictures {
			output.writeln('${picture.pts} ${picture.hash}')!
		}
		count += samples.len
	}
	return count
}

fn audio_report(root string, output_dir string, mut rendition media.SplitVodRendition, mut report os.File) !int {
	mut output := os.create(os.join_path(output_dir, 'audio.s16le'))!
	defer { output.close() }
	mut decoder := media.new_aac_decoder(rendition.track()!)!
	mut pcm := []u8{len: 4096}
	mut count := 0
	for {
		segment := rendition.next_segment() or { break }
		data := read_resource(root, segment.uri, '.m4s', max_segment_bytes)!
		samples := rendition.demux_next(data)!
		check(samples.len <= max_probe_audio_units - count, 'probe AAC unit count exceeded')!
		for sample in samples {
			record_packet(mut report, 'audio', sample)!
			check(sample.duration == 1024 && sample.timescale == 48000,
				'unexpected AAC sample clock')!
			frame := decoder.decode(sample)!
			check(frame.pts == sample.pts, 'unexpected AAC frame PTS')!
			write_pcm(mut output, frame, mut pcm)!
		}
		count += samples.len
	}
	return count
}

fn run(root string, output_dir string) ! {
	master := read_playlist(root, 'master.m3u8')!
	selection := media.select_split_vod(master, 0, 'Tone')!
	mut video := open_lane(root, selection.video_uri, .avc)!
	mut audio := open_lane(root, selection.audio_uri, .aac)!
	check(!os.exists(output_dir) && !os.is_link(output_dir), 'output directory must be new')!
	os.mkdir(output_dir, mode: 0o700)!
	mut packets := os.create(os.join_path(output_dir, 'packets.csv'))!
	defer { packets.close() }
	video_count := video_report(root, output_dir, mut video, mut packets)!
	audio_count := audio_report(root, output_dir, mut audio, mut packets)!
	span := media.split_vod_overlap(video, audio)!
	println(
		'video=${video_count} audio=${audio_count} common=${span.start.ticks}/${span.start.timescale}..' +
		'${span.end.ticks}/${span.end.timescale}')
}

struct ProbeVideo {
	width int = 640
	height int = 360
	avc media.AvcDecoderOptions
	large_hd_fragments bool
}

fn native_probe_video(height int, compat bool, large_hd_fragments bool) ProbeVideo {
	width := match height {
		480 { 854 }
		720 { 1280 }
		else { 1920 }
	}
	return ProbeVideo{
		width: width
		height: height
		large_hd_fragments: large_hd_fragments
		avc: media.AvcDecoderOptions{
			allow_avc_480p: height == 480
			allow_cabac_720p: height == 720
			allow_cabac_1080p_probe: height == 1080
			allow_x264_cabac_padding_bit: compat
		}
	}
}

// Linux wait4 can include the parent image's RSS before exec. Read the
// probe's own high-water mark so even admission-only stops are measurable.
fn print_soak_rss() {
	$if linux {
		status := os.read_file('/proc/self/status') or { return }
		for line in status.split_into_lines() {
			if line.starts_with('VmHWM:') {
				fields := line.fields()
				if fields.len == 3 {
					println('peak_rss_KiB=${fields[1]}')
				}
				return
			}
		}
	}
}

fn main() {
	$if hd_index_probe ? {
		$if windows {
			if os.args.len == 2 && os.args[1] == '--pace-cpu-pair' {
				pace_cpu_pair() or { pace_fail(err) }
				return
			}
		}
		if os.args.len in [5, 7] && os.args[1] in ['--paced-720p', '--paced-720p-audit',
			'--paced-1080p', '--paced-1080p-audit', '--profile-720p-avc', '--profile-720p-aac'] {
			paced_args(os.args) or { pace_fail(err) }
			return
		}
		$if linux {
		if os.args.len == 4 && os.args[1] == '--indexed-checks' {
			indexed_file_checks(os.real_path(os.args[2]), os.args[3]) or {
				eprintln(err.msg())
				exit(1)
			}
			return
		}
		}
		if os.args.len in [4, 5] && os.args[1] in ['--indexed-720p', '--indexed-1080p'] {
			height := if os.args[1] == '--indexed-720p' { 720 } else { 1080 }
			indexed_command(os.real_path(os.args[2]), os.args[3], height, os.args[4] or { '' }) or {
				eprintln(err.msg())
				exit(1)
			}
			return
		}
	}
	if os.args.len == 4 && os.args[1] in ['--decode-prefix-720p', '--decode-prefix-1080p',
		'--decode-prefix-720p-512', '--decode-prefix-1080p-512'] {
		height := if os.args[1].contains('720p') { 720 } else { 1080 }
		run_decode_prefix(os.real_path(os.args[2]), os.args[3],
			native_probe_video(height, true, os.args[1].ends_with('-512'))) or {
			eprintln(err.msg())
			exit(1)
		}
		return
	}
	if os.args.len > 1 && os.args[1] in ['--seek', '--seek-linear-edits',
		'--seek-linear-edits-720p', '--seek-linear-edits-1080p',
		'--seek-linear-edits-720p-512', '--seek-linear-edits-1080p-512'] {
		profile := match os.args[1] {
			'--seek-linear-edits' { native_probe_video(480, true, false) }
			'--seek-linear-edits-720p', '--seek-linear-edits-720p-512' {
				native_probe_video(720, true, os.args[1].ends_with('-512'))
			}
			'--seek-linear-edits-1080p', '--seek-linear-edits-1080p-512' {
				native_probe_video(1080, true, os.args[1].ends_with('-512'))
			}
			else { ProbeVideo{} }
		}
		seek_command(os.args[2..], profile) or {
			eprintln(err.msg())
			exit(1)
		}
		return
	}
	mode := if os.args.len == 4 { os.args[1] } else { '' }
	hd_height := match mode {
		'--stream-native-720p', '--stream-native-720p-strict', '--stream-native-720p-512',
		'--soak-720p', '--soak-720p-512' { 720 }
		'--stream-native-1080p', '--stream-native-1080p-strict', '--stream-native-1080p-512',
		'--soak-1080p', '--soak-1080p-512' { 1080 }
		else { 0 }
	}
	linear_edit := mode == '--stream-native-480p-linear-edit' || hd_height != 0
	allow_tail := mode == '--stream-native-480p-tail' || mode == '--stream-native-480p-linear-edit'
	profile := if hd_height != 0 {
		native_probe_video(hd_height, !mode.ends_with('-strict'), mode.ends_with('-512'))
	} else if allow_tail || mode == '--stream-native-480p' {
		native_probe_video(480, true, false)
	} else {
		ProbeVideo{}
	}
	streaming := mode == '--stream' || profile.height != 360
	arg := if streaming { 2 } else { 1 }
	if os.args.len != arg + 2 || !os.is_dir(os.args[arg]) {
		eprintln('usage: standard_vod_probe [--stream|--stream-native-480p|--stream-native-480p-tail|--stream-native-480p-linear-edit|--stream-native-720p[-strict]|--stream-native-1080p[-strict]] /path/to/generated/fixture /path/to/new/output-directory')
		exit(2)
	}
	root := os.real_path(os.args[arg])
	output := os.args[arg + 1]
	if streaming {
		soak := mode.starts_with('--soak-')
		run_stream(root, output, profile, allow_tail, linear_edit, soak) or {
			if soak {
				print_soak_rss()
			}
			eprintln(err.msg())
			exit(1)
		}
		if soak {
			print_soak_rss()
		}
	} else {
		run(root, output) or {
			eprintln(err.msg())
			exit(1)
		}
	}
}
