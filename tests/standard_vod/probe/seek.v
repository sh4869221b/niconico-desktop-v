module main

import media
import os
import strconv

fn seek_command(args []string, profile ProbeVideo) ! {
	edited := profile.height != 360
	check(args.len == 6 && os.is_dir(args[0]),
		'usage: standard_vod_probe --seek|--seek-linear-edits fixture output ticks timescale video_index audio_index')!
	ticks := strconv.parse_int(args[2], 10, 64)!
	timescale := strconv.parse_uint(args[3], 10, 32)!
	video_index := strconv.atoi(args[4])!
	audio_index := strconv.atoi(args[5])!
	root := os.real_path(args[0])
	master := read_playlist(root, 'master.m3u8')!
	audio_name := if edited { 'audio_1' } else { 'Tone' }
	selection := media.select_split_vod(master, 0, audio_name)!
	video := open_lane_for_mode(root, selection.video_uri, .avc, edited)!
	audio := open_lane_for_mode(root, selection.audio_uri, .aac, edited)!
	point := media.VodSeekPoint{
		target:        media.VodTime{ticks, u32(timescale)}
		video_segment: video_index
		audio_segment: audio_index
		generation:    2
	}
	mut stream := probe_seek(video, audio, point, profile)!
	old_requests := previous_seek_requests(root, video, audio, point, profile)!
	run_seek(root, args[1], mut stream, old_requests, point.generation, profile)!
}

fn probe_seek(video media.SplitVodRendition, audio media.SplitVodRendition, point media.VodSeekPoint,
	profile ProbeVideo) !media.SplitVodStream {
	if profile.height != 360 {
		return media.new_split_vod_seek_with_linear_edits(video, audio, point, media.SplitVodStreamOptions{
			avc: profile.avc
			allow_short_final_aac: profile.height == 480
			allow_hd_video_fragment_512k: profile.large_hd_fragments
		})
	}
	return media.new_split_vod_seek(video, audio, point)
}

fn previous_seek_requests(root string, video media.SplitVodRendition, audio media.SplitVodRendition,
	point media.VodSeekPoint, profile ProbeVideo) ![]media.VodStreamNeed {
	mut previous := probe_seek(video, audio, media.VodSeekPoint{
		...point
		generation: point.generation - 1
	}, profile)!
	event := previous.pull(media.split_vod_video_budget)!
	if event !is media.VodStreamNeed || event.codec != .avc {
		return error('expected an old-generation video request')
	}
	mut requests := [event as media.VodStreamNeed]
	if profile.height != 360 {
		data := read_pending_fragment(root, &previous, event)!
		// For a rejected target, let the actual experiment report its own
		// validation error after exercising stale video delivery.
		previous.supply(event, data) or { return requests }
		next := previous.pull(media.split_vod_video_budget)!
		if next !is media.VodStreamNeed || next.codec != .aac {
			return error('expected an old-generation audio request')
		}
		requests << (next as media.VodStreamNeed)
	}
	return requests
}

fn check_rejected_delivery(mut stream media.SplitVodStream, pending media.VodStreamNeed,
	response media.VodStreamNeed, data []u8, budget int) ! {
	before := stream.stats()
	mut rejected := false
	stream.supply(response, data) or { rejected = true }
	check(rejected && stream.stats() == before, 'rejected seek response advanced decoder state')!
	waiting := stream.pull(budget)!
	check(waiting is media.VodStreamNeed && waiting == pending,
		'rejected seek response consumed request')!
}

fn run_seek(root string, output_dir string, mut stream media.SplitVodStream,
	old_requests []media.VodStreamNeed, generation u64, profile ProbeVideo) ! {
	check(!os.exists(output_dir) && !os.is_link(output_dir), 'output directory must be new')!
	os.mkdir(output_dir, mode: 0o700)!
	mut packets := os.create(os.join_path(output_dir, 'packets.csv'))!
	defer { packets.close() }
	mut pictures := os.create(os.join_path(output_dir, 'video.sha256'))!
	defer { pictures.close() }
	mut audio_out := os.create(os.join_path(output_dir, 'audio.s16le'))!
	defer { audio_out.close() }

	mut pcm := []u8{len: 4096}
	mut sink := []media.VideoFrame{cap: media.split_vod_video_budget}
	mut budget := 0 // A prepared seek must respect an initially full consumer.
	mut video_count, mut audio_count := 0, 0
	mut video_requests, mut audio_requests := 0, 0
	mut rejected_stale, mut retried, mut blocked := 0, 0, 0
	mut boundary_requests, mut boundary_recovery := 0, 0
	mut initial_audio := ?media.VodStreamNeed(none)
	mut combined_peak := 0
	for {
		before := stream.stats()
		event := stream.pull(budget)!
		after := stream.stats()
		// Preroll can release several images within one pull. Its exact
		// internal peak is measured with an empty consumer in this probe.
		combined := sink.len + if before.video_decoded == 0 {
			after.video_in_flight_max
		} else {
			before.video_held + after.video_decoded - before.video_decoded
		}
		if combined > combined_peak {
			combined_peak = combined
		}
		check(combined <= media.split_vod_video_budget, 'seek exceeded combined picture budget')!
		match event {
			media.VodStreamNeed {
				check(event.generation == generation, 'seek request lost its generation')!
				check(os.is_file(os.join_path(root, event.segment.uri)),
					'missing seek probe fragment ${event.segment.uri}')!
				mut data := read_pending_fragment(root, &stream, event)!
				for stale in old_requests {
					if stale.codec == event.codec && stale.segment == event.segment
						&& stale.request_id == event.request_id {
						check_rejected_delivery(mut stream, event, stale, data, budget)!
						rejected_stale++
					}
				}
				mut current := event
				if event.request_id == 0 {
					check_rejected_delivery(mut stream, event, event, data[..data.len - 1], budget)!
					retried++
					if event.codec == .aac && initial_audio == none {
						initial_audio = event
					}
				} else {
					boundary_requests++
					if boundary_requests == 1 && os.getenv('NICO_TEST_AAC_BOUNDARY_RETRY') == '1' {
						first := initial_audio or {
							return error('missing initial AAC target request')
						}
						current = exercise_boundary_recovery(root, mut stream, event, first, data,
							budget)!
						boundary_recovery++
					}
				}
				stream.supply(current, data)!
				if profile.height != 360 {
					// The stream owns only its copied samples after supply.
					for i in 0 .. data.len {
						data[i] = 0
					}
				}
				if event.codec == .avc {
					video_requests++
				} else {
					audio_requests++
				}
			}
			media.VodStreamBlocked {
				check(after == before && event.video_slots > budget
					&& event.video_slots <= media.split_vod_video_budget,
					'blocked seek request changed decode state or exceeded capacity')!
				sink.clear()
				budget = media.split_vod_video_budget
				blocked++
			}
			media.VodStreamVideo {
				sink << event.frame
				budget = media.split_vod_video_budget - sink.len
				packets.writeln('video,${event.dts},${event.frame.pts},${event.duration}')!
				pictures.writeln('${event.frame.pts} ${picture_digest_at_size(event.frame, profile.width, profile.height)!}')!
				video_count++
				check(video_count <= max_probe_video_pictures, 'probe seek picture count exceeded')!
			}
			media.VodStreamAudio {
				frame := event.frame
				check(frame.sample_rate == 48000 && frame.timescale == 48000 && frame.channels == 2
					&& event.dts == frame.pts && event.duration > 0 && event.duration <= 1024
					&& frame.pcm.len == int(event.duration) * frame.channels,
					'invalid trimmed seek audio frame')!
				packets.writeln('audio,${event.dts},${frame.pts},${event.duration}')!
				write_pcm_slice(mut audio_out, frame.pcm, mut pcm)!
				audio_count++
				check(audio_count <= max_probe_audio_units, 'probe seek AAC unit count exceeded')!
			}
			media.VodStreamEnd {
				check(after.video_held == 0 && after.audio_decoded == audio_count + 1
					&& rejected_stale == old_requests.len && blocked > 0
					&& retried + boundary_requests == video_requests + audio_requests,
					'seek did not drain or exercise the retry and capacity paths')!
				span := event.overlap
				println('video=${video_count} audio=${audio_count} video_decoded=${after.video_decoded} audio_decoded=${after.audio_decoded} held_peak=${after.video_in_flight_max} dpb_peak=${after.avc_dpb_max} combined_peak=${combined_peak} blocked=${blocked} stale=${rejected_stale} retried=${retried} video_requests=${video_requests} audio_requests=${audio_requests} boundary_requests=${boundary_requests} boundary_recovery=${boundary_recovery}')
				println('common=${span.start.ticks}/${span.start.timescale}..${span.end.ticks}/${span.end.timescale}')
				return
			}
		}
	}
}
