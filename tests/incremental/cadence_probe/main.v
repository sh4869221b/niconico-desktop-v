module main

import crypto.sha256
import math
import media
import os
import time

// This offline probe deliberately bypasses the application's smaller page limits.
// The probe retains no decoded presentation queue. Decoder reference pictures live across AUs.
fn require(condition bool, message string) ! {
	if !condition {
		return error(message)
	}
}

struct PageStats {
mut:
	avc_ns         u64
	aac_ns         u64
	parse_ns       u64
	max_picture_ns u64
	over_period    int
	pcm_lsb        int
}

fn check_page(dir string, page int, fps int, init media.InitSegment, hashes []string,
	oracle []u8, mut continuous media.AacDecoder) !PageStats {
	count := fps * 8 / 5
	video, audio := init.tracks[0], init.tracks[1]
	data := os.read_bytes(os.join_path(dir, 'seg${page}.m4s'))!
	started := time.sys_mono_now()
	samples := media.demux_fragment(init, data)!
	mut stats := PageStats{
		parse_ns: time.sys_mono_now() - started
	}
	mut avc := media.new_avc_decoder(video)!
	mut aac := media.new_aac_decoder(audio)!
	mut vi, mut ai := 0, 0
	preroll := if page == 0 { 0 } else { 1 }
	display := [0, 3, 1, 2]!
	for s in samples {
		if s.track_id == video.id {
			pts := page * count + vi / 4 * 4 + display[vi % 4]
			require(vi < count && s.dts == page * count + vi && s.pts == pts && s.duration == 1
				&& s.timescale == u32(fps) && s.sync == (vi % 4 == 0),
				'page ${page} video ${vi} DTS/PTS/duration/sync')!
			t := time.sys_mono_now()
			frame := avc.decode(s)!
			elapsed := time.sys_mono_now() - t
			stats.avc_ns += elapsed
			if elapsed > stats.max_picture_ns {
				stats.max_picture_ns = elapsed
			}
			if elapsed * u64(fps) > 1_000_000_000 {
				stats.over_period++
			}
			require(frame.pts == pts && frame.timescale == u32(fps) && frame.width == 640
				&& frame.height == 360 && frame.y.len == 230400 && frame.cb.len == 57600
				&& frame.cr.len == 57600, 'page ${page} picture ${vi} geometry/PTS')!
			mut digest := sha256.new()
			digest.write(frame.y)!
			digest.write(frame.cb)!
			digest.write(frame.cr)!
			require(digest.sum([]u8{}).hex() == hashes[pts],
				'FFmpeg picture mismatch at PTS ${pts}')!
			vi++
		} else {
			source_au := page * 75 + ai - preroll
			require(ai < 75 + preroll && s.track_id == audio.id && s.pts == source_au * 1024
				&& s.dts == s.pts && s.duration == 1024 && s.timescale == 48000,
				'page ${page} audio ${ai} timeline')!
			t := time.sys_mono_now()
			frame := aac.decode(s)!
			stats.aac_ns += time.sys_mono_now() - t
			require(frame.sample_rate == 48000 && frame.channels == 2 && frame.pcm.len == 2048,
				'page ${page} audio ${ai} format')!
			if ai >= preroll {
				// A second decoder receives every AU exactly once, with no page reset.
				reference := continuous.decode(s)!
				require(reference.pcm == frame.pcm, 'PCM changed at page ${page}, AU ${ai}')!
				for i, value in frame.pcm {
					offset := (source_au * 2048 + i) * 2
					expected := int(i16(u16(oracle[offset]) | u16(oracle[offset + 1]) << 8))
					delta := math.abs(int(value) - expected)
					if delta > stats.pcm_lsb {
						stats.pcm_lsb = delta
					}
				}
			}
			ai++
		}
	}
	require(vi == count && ai == 75 + preroll, 'page ${page} is incomplete')!
	require(stats.pcm_lsb <= 1, 'page ${page} FFmpeg s16 difference ${stats.pcm_lsb} LSB')!
	return stats
}

fn main() {
	if os.args.len != 2 {
		eprintln('usage: cadence_probe /path/to/generated/{25,30}')
		exit(2)
	}
	dir := os.args[1]
	init := media.parse_init(os.read_bytes(os.join_path(dir, 'init.mp4'))!)!
	require(init.tracks.len == 2 && init.tracks[0].codec == .avc && init.tracks[1].codec == .aac
		&& init.tracks[1].timescale == 48000, 'expected AVC and stereo AAC fixture')!
	fps := int(init.tracks[0].timescale)
	require(fps in [25, 30], 'expected 25 or 30 fps')!
	hashes := os.read_lines(os.join_path(dir, 'display.sha256'))!
	pcm := os.read_bytes(os.join_path(dir, 'ffmpeg.s16le'))!
	require(hashes.len == 2 * fps * 8 / 5 && pcm.len == 2 * 75 * 1024 * 4,
		'incomplete FFmpeg picture or stereo PCM oracle')!
	mut continuous := media.new_aac_decoder(init.tracks[1])!
	for page in 0 .. 2 {
		stats := check_page(dir, page, fps, init, hashes, pcm, mut continuous)!
		println('fps=${fps} page=${page} pictures=${fps * 8 / 5} stereo_frames=76800 parse_ns=${stats.parse_ns} avc_ns=${stats.avc_ns} aac_ns=${stats.aac_ns} max_picture_ns=${stats.max_picture_ns} over_picture_period=${stats.over_period} max_pcm_lsb=${stats.pcm_lsb}')
	}
}
