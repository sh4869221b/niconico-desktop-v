module main

import media
import os

fn run_stream(root string, output_dir string, profile ProbeVideo, allow_tail bool, linear_edit bool, soak bool) ! {
	master := read_playlist(root, 'master.m3u8')!
	name := if profile.height != 360 { 'audio_1' } else { 'Tone' }
	selection := media.select_split_vod(master, 0, name)!
	video := open_lane_for_mode(root, selection.video_uri, .avc, linear_edit)!
	audio := open_lane_for_mode(root, selection.audio_uri, .aac, linear_edit)!
	mut stream := media.new_split_vod_stream_with_options(video, audio, media.SplitVodStreamOptions{
		avc: profile.avc
		allow_short_final_aac: allow_tail
		allow_hd_video_fragment_512k: profile.large_hd_fragments
	})!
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
	mut video_count, mut audio_count := 0, 0
	mut video_requests, mut audio_requests := 0, 0
	mut video_stalls, mut audio_stalls := 0, 0
	mut blocked, mut sink_peak, mut combined_peak := 0, 0, 0
	mut held_peak := 0
	mut retried := 0
	mut last_video_segment := ''
	picture_limit := if soak { max_soak_video_pictures } else { max_probe_video_pictures }
	audio_limit := if soak { max_soak_audio_units } else { max_probe_audio_units }
	for {
		slots := media.split_vod_video_budget - sink.len
		prior := stream.stats()
		event := stream.pull(slots) or {
			if soak {
				failed := stream.stats()
				return error('stage=pull last_video=${last_video_segment} video_decoded=${failed.video_decoded} video_emitted=${video_count} audio_emitted=${audio_count}: ${err.msg()}')
			}
			return err
		}
		match event {
			media.VodStreamNeed {
				before := stream.stats()
				is_video := event.codec == .avc
				later := if is_video { video_requests > 0 } else { audio_requests > 0 }
				if later {
					// Simulate a delayed provider without advancing either decoder.
					for _ in 0 .. 3 {
						waiting := stream.pull(slots)!
						if waiting is media.VodStreamNeed {
							check(waiting.codec == event.codec && waiting.segment == event.segment,
								'stalled request changed')!
						} else {
							return error('media advanced with a pending fragment')
						}
						check(stream.stats() == before, 'decoders advanced during the wait')!
					}
					if is_video {
						video_stalls++
					} else {
						audio_stalls++
					}
				}
				data := read_pending_fragment(root, &stream, event) or {
					if soak {
						return error('stage=read codec=${event.codec} fragment=${event.segment.uri} video_decoded=${before.video_decoded} video_emitted=${video_count} audio_emitted=${audio_count}: ${err.msg()}')
					}
					return err
				}
				if later {
					mut rejected := false
					stream.supply(event, data[..data.len - 1]) or { rejected = true }
					check(rejected, 'truncated fragment was accepted')!
					check(stream.stats() == before, 'decoders advanced on rejected fragment')!
					retried++
				}
				stream.supply(event, data) or {
					if soak {
						return error('stage=supply codec=${event.codec} fragment=${event.segment.uri} video_decoded=${before.video_decoded} video_emitted=${video_count} audio_emitted=${audio_count}: ${err.msg()}')
					}
					return err
				}
				if is_video {
					last_video_segment = event.segment.uri
					video_requests++
				} else {
					audio_requests++
				}
			}
			media.VodStreamBlocked {
				check(stream.stats() == prior, 'decoders advanced without available picture slots')!
				check(sink.len > 0 && slots < event.video_slots
					&& event.video_slots <= media.split_vod_video_budget,
					'invalid picture budget wait')!
				sink = []media.VideoFrame{cap: media.split_vod_video_budget}
				blocked++
			}
			media.VodStreamVideo {
				frame := event.frame
				stats := stream.stats()
				if video_count == 0 {
					check(stats.video_decoded == 1 && video_requests == 1,
						'first picture waited for the rest of the first fragment')!
					println('first_video_pts=${frame.pts}/${frame.timescale} decoded=${stats.video_decoded} video_fragments=${video_requests}')
				}
				sink << frame
				if sink.len > sink_peak {
					sink_peak = sink.len
				}
				// Count the newly decoded frames before transferring the head picture to the sink.
				in_flight := sink.len - 1 + prior.video_held + stats.video_decoded -
					prior.video_decoded
				if in_flight > combined_peak {
					combined_peak = in_flight
				}
				if stats.video_held > held_peak {
					held_peak = stats.video_held
				}
				check(combined_peak <= media.split_vod_video_budget,
					'combined picture budget exceeded')!
				packets.writeln('video,${event.dts},${frame.pts},${event.duration}')!
				pictures.writeln('${frame.pts} ${picture_digest_at_size(frame, profile.width, profile.height)!}')!
				video_count++
				check(video_count <= picture_limit, 'probe picture count exceeded')!
			}
			media.VodStreamAudio {
				frame := event.frame
				packets.writeln('audio,${event.dts},${frame.pts},${event.duration}')!
				if allow_tail && event.duration < 1024 {
					check(frame.timescale == 48000 && frame.sample_rate == 48000 && frame.channels == 2
						&& frame.pcm.len == int(event.duration) * frame.channels, 'invalid final AAC PCM length')!
					write_pcm_slice(mut audio_out, frame.pcm, mut pcm)!
				} else {
					write_pcm(mut audio_out, frame, mut pcm)!
				}
				audio_count++
				check(audio_count <= audio_limit, 'probe AAC unit count exceeded')!
			}
			media.VodStreamEnd {
				stats := stream.stats()
				check(stats.video_held == 0 && stats.video_decoded == video_count
					&& stats.audio_decoded == audio_count, 'incomplete final drain')!
				check(blocked > 0 && video_stalls > 0 && audio_stalls > 0,
					'probe missed a wait boundary')!
				println('held_peak=${held_peak} present_peak=${stats.video_in_flight_max} dpb_peak=${stats.avc_dpb_max} sink_peak=${sink_peak} combined_peak=${combined_peak} blocked=${blocked} video_stalls=${video_stalls} audio_stalls=${audio_stalls} retried=${retried}')
				span := event.overlap
				println('video=${video_count} audio=${audio_count} common=${span.start.ticks}/${span.start.timescale}..${span.end.ticks}/${span.end.timescale}')
				return
			}
		}
	}
}
