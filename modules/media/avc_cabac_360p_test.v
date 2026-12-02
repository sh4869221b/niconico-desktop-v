module media

import crypto.sha256
import encoding.binary
import encoding.hex
import os
import time

const avc_360p_width = 640
const avc_360p_height = 360
const avc_360p_coded_height = 368
const avc_360p_frames = 12

fn test_cabac_360p_bounds() ! {
	base := Track{
		id:        1
		timescale: 30
		codec:     .avc
	}
	// Synthetic SPS with exactly 40×23 coded macroblocks and the fixture PPS.
	at_cap := hex.decode('0164001effe1000a6764001eacb405017c8001000568ee0b2c8bfdf8f800')!
	decoder := new_avc_decoder(Track{ ...base, config: at_cap })!
	assert decoder.sps.mb_width * decoder.sps.mb_height == 920
	assert avc_cabac_single_slice_budget(max_avc_sample, 920)! == 44827562
	for config, reason in {
		// 41×23 and 40×24.
		'0164001effe1000a6764001eacb405217c8001000568ee0b2c8bfdf8f800':                                   'High AVC CABAC picture exceeds the supported macroblock dimensions'
		'0164001effe1000a6764001eacb405018c8001000568ee0b2c8bfdf8f800':                                   'High AVC CABAC picture exceeds the supported macroblock dimensions'
		// Width in MBs is 2^31−1, a valid Exp-Golomb input rejected before products.
		'0164001effe100116764001eacb40000030003fffffff85f2001000568ee0b2c8bfdf8f800':                     'unsupported AVC picture dimensions or interlace'
		// Horizontal or vertical crop removes the complete plane, or an offset is 2^31−2.
		'0164001effe1000c6764001eacb405017e01405a01000568ee0b2c8bfdf8f800':                               'invalid AVC picture cropping'
		'0164001effe1000c6764001eacb405017fa0170801000568ee0b2c8bfdf8f800':                               'invalid AVC picture cropping'
		'0164001effe1001b6764001eacb405017e0000030007fffffff0000003003fffffffe801000568ee0b2c8bfdf8f800': 'invalid AVC picture cropping'
	} {
		if _ := new_avc_decoder(Track{ ...base, config: hex.decode(config)! }) {
			assert false, 'accepted an out-of-budget SPS'
		} else {
			assert err.msg() == reason
		}
	}
	mut limit := new_avc_decoder(Track{ ...base, config: at_cap })!
	if _ := limit.decode(Sample{
		track_id:  base.id
		timescale: base.timescale
		data:      []u8{len: max_avc_sample + 1}
	})
	{
		assert false, 'accepted an oversized AVC sample'
	} else {
		assert err.msg() == 'AVC sample exceeds size limit'
	}
}

fn test_cabac_crop_packs_all_four_sides() {
	frame := VideoFrame{
		width:     10
		height:    10
		y:         []u8{len: 100, init: u8(index)}
		cb:        []u8{len: 25, init: u8(index)}
		cr:        []u8{len: 25, init: u8(24 - index)}
		pts:       -1
		timescale: 30
	}
	output := frame.cropped(AvcCrop{1, 2, 2, 1})
	assert output.width == 4 && output.height == 4
	assert output.pts == frame.pts && output.timescale == frame.timescale
	assert output.y == [u8(42), 43, 44, 45, 52, 53, 54, 55, 62, 63, 64, 65, 72, 73, 74, 75]
	assert output.cb == [u8(11), 12, 16, 17]
	assert output.cr == [u8(13), 12, 8, 7]
}

fn avc_360p_samples(dir string) !(Track, []Sample) {
	data := os.read_bytes(os.join_path(dir, 'motion_360p.mp4'))!
	moofs := boxes(data, 0, data.len)!.filter(it.kind == 'moof')
	assert moofs.len == avc_360p_frames
	init := parse_init(data[..moofs[0].start])!
	samples := demux_fragment(init, data[moofs[0].start..])!
	assert samples.len == avc_360p_frames
	// The backing MP4 buffer belongs to this helper. Keep each test payload alive.
	return init.tracks[0], samples.map(Sample{ ...it, data: it.data.clone() })
}

fn avc_360p_check_planes(frame VideoFrame, expected []u8, width int, height int) {
	assert frame.width == width && frame.height == height
	y_size := width * height
	c_size := y_size / 4
	assert frame.y == expected[..y_size]
	assert frame.cb == expected[y_size..y_size + c_size]
	assert frame.cr == expected[y_size + c_size..]
}

fn test_cabac_native_360p_matches_visible_and_coded_ffmpeg_reference() ! {
	dir := os.getenv('NICO_AVC_CABAC_360P_TESTDATA')
	if dir == '' {
		return
	}
	track, samples := avc_360p_samples(dir)!
	mut decoder := new_avc_decoder(track)!
	assert decoder.sps.crop == AvcCrop{0, 0, 0, 4}
	visible := os.read_bytes(os.join_path(dir, 'motion_360p.yuv'))!
	coded := os.read_bytes(os.join_path(dir, 'motion_360p_coded.yuv'))!
	unfiltered := os.read_bytes(os.join_path(dir, 'motion_360p_unfiltered_p.yuv'))!
	assert sha256.sum(visible).hex() == 'c35880d94eb96eb003a22e940f30afa7de1486d3e906cee141f9cbbd0b36cffc'
	assert sha256.sum(coded).hex() == '65af530f9ce1b4e3b17ebf9a0ecbb47c6f9c575ceedb9fa3a9fdf6383ce904ed'
	size := avc_360p_width * avc_360p_height * 3 / 2
	coded_size := avc_360p_width * avc_360p_coded_height * 3 / 2
	assert visible.len == avc_360p_frames * size && coded.len == avc_360p_frames * coded_size
	assert visible[..size] == unfiltered[..size]
	assert visible[11 * size..] == visible[10 * size..11 * size]
	assert visible[11 * size..] != unfiltered[11 * size..]
	for index, sample in samples {
		if index == 1 {
			// Keep the length prefix valid to reach CABAC with a truncated payload.
			mut short := sample.data[..sample.data.len / 2].clone()
			binary.big_endian_put_u32(mut short, u32(short.len - 4))
			if _ := decoder.decode(Sample{ ...sample, data: short }) {
				assert false, 'accepted a truncated 360p P slice'
			}
		}
		frame := decoder.decode(sample)!
		assert frame.pts == sample.pts && frame.timescale == sample.timescale
		avc_360p_check_planes(frame, visible[index * size..(index + 1) * size], avc_360p_width,
			avc_360p_height)
		stored := decoder.reference or { return error('missing reference after valid picture') }
		avc_360p_check_planes(stored.frames[0], coded[index * coded_size..(index + 1) * coded_size],
			avc_360p_width, avc_360p_coded_height)
		if index == 0 {
			// P1's downward motion uses coded rows below the displayed IDR.
			mut changed_y := stored.frames[0].y.clone()
			for pos in avc_360p_width * avc_360p_height .. changed_y.len {
				changed_y[pos] = 0
			}
			mut control := decoder
			mut altered := stored.frames
			altered[0] = VideoFrame{
				...stored.frames[0]
				y: changed_y
			}
			control.reference = AvcReference{
				...stored
				frames: altered
			}
			changed := control.decode(samples[1])!
			assert changed.y != visible[size..size + avc_360p_width * avc_360p_height]
		}
	}
}

fn test_cabac_native_360p_throughput() ! {
	$if avc_360p_bench ? {
		dir := os.getenv('NICO_AVC_CABAC_360P_TESTDATA')
		if dir == '' {
			return error('NICO_AVC_CABAC_360P_TESTDATA is required for the benchmark')
		}
		track, samples := avc_360p_samples(dir)!
		mut decoder := new_avc_decoder(track)!
		// Each pass starts at the same native IDR, with no retained output frames.
		passes := 25
		timer := time.new_stopwatch()
		for _ in 0 .. passes {
			for sample in samples {
				frame := decoder.decode(sample)!
				assert frame.height == avc_360p_height
			}
		}
		frames := passes * samples.len
		seconds := f64(timer.elapsed().nanoseconds()) / 1000000000.0
		println('${frames} pictures in ${seconds:.3} s, ${f64(frames) / seconds:.1} fps')
	}
}
