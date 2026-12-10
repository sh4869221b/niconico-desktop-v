module playback

import json2
import time

fn ffmpeg_live_worker(job &FFmpegJob, url string, path string, target_ms i64,
	out chan FFmpegStreamEvent, done chan bool) {
	defer { done <- true }
	$if windows && amd64 {
		ffmpeg_live_run(job, url, path, target_ms, out) or {
			ffmpeg_emit(job, out, FFmpegStreamEvent{failure: err.msg()}) or {}
			return
		}
		ffmpeg_emit(job, out, FFmpegStreamEvent{finished: true}) or {}
	}
}

fn ffmpeg_live_run(job &FFmpegJob, url string, path string, target_ms i64, out chan FFmpegStreamEvent) ! {
	$if windows && amd64 {
		tools := ffmpeg_tools(job, path)!
		input := ffmpeg_source_args()
		meta := run_ffmpeg_child(job, tools.ffprobe, ['-v', 'error', ...input, '-read_intervals',
			'%+3', '-show_packets', '-show_entries',
			'format=duration:packet=stream_index,pts_time,duration_time:stream=index,codec_type',
			'-of', 'json', url], 128 * 1024, 10 * time.second)!
		info := json2.decode[FFmpegInputInfo](meta)!
		origin, _ := ffmpeg_input_span(info)!
		duration := ffmpeg_source_us(info.format.duration, false)! / 1000
		if target_ms < 0 || target_ms >= duration { return error('FFmpeg のシーク位置が範囲外です。') }
		mut audio_start := ffmpeg_max_duration
		for packet in info.packets {
			if info.streams.any(it.index == packet.stream_index && it.codec_type == 'audio') {
				pts := ffmpeg_source_us(packet.pts_time, true)!
				if pts < audio_start { audio_start = pts }
			}
		}
		if audio_start - origin > 2_000_000 { return error('FFmpeg の音声開始位置が範囲外です。') }
		ffmpeg_emit(job, out, FFmpegStreamEvent{
			duration_ms: duration
			sample: FFmpegSample{ms: (audio_start - origin) / 1000}
		})!
		ffmpeg_stream_platform(job, tools.ffmpeg, ffmpeg_stream_args(input, url, origin, target_ms), out)!
	}
}

fn ffmpeg_stream_args(input []string, url string, origin i64, target_ms i64) []string {
	mut coarse := []string{}
	// Leave a bounded priming interval for the decoder around the requested
	// boundary. This path advertises software decode and never tries a GPU.
	if target_ms > 6000 {
		coarse = ['-seek_timestamp', '1', '-noaccurate_seek', '-ss',
			ffmpeg_seconds(origin + (target_ms - 4000) * 1000)]
	}
	start := ffmpeg_seconds(origin + target_ms * 1000)
	shift := ffmpeg_seconds(origin)
	return ['-nostdin', '-hide_banner', '-v', 'error', '-xerror', '-copyts',
		'-hwaccel', 'none', ...input, ...coarse, '-threads', '2', '-max_pixels', '8294400', '-i', url,
		'-map', '0:v:0', '-map', '0:a:0', '-vf',
		'trim=start=${start},setpts=PTS-(${shift})/TB,scale=640:360:force_original_aspect_ratio=decrease,pad=640:360:(ow-iw)/2:(oh-ih)/2,setsar=1',
		'-af', 'aresample=48000,atrim=start=${start},asetpts=PTS-(${shift})/TB',
		'-filter_threads', '1', '-c:v', 'rawvideo', '-pix_fmt', 'bgra', '-threads:v', '1',
		'-fps_mode', 'passthrough', '-enc_time_base:v', 'filter', '-c:a', 'pcm_s16le', '-ac', '2',
		'-avoid_negative_ts', 'disabled', '-map_metadata', '-1', '-map_chapters', '-1',
		'-allow_raw_vfw', '1', '-cluster_time_limit', '100', '-live', '1', '-write_crc32', '0',
		'-flush_packets', '1', '-f', 'matroska', 'pipe:1']
}
