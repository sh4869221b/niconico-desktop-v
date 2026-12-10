module playback

import json2
import time

const ffmpeg_live_seek_limit_ms = i64(180_000)

fn ffmpeg_live_worker(job &FFmpegJob, url string, path string, target_ms i64, gpu ?FFmpegGPUProbe,
	out chan FFmpegStreamEvent, done chan bool) {
	defer { done <- true }
	$if windows && amd64 {
		ffmpeg_live_run(job, url, path, target_ms, gpu, out) or {
			ffmpeg_emit(job, out, FFmpegStreamEvent{failure: err.msg()}) or {}
			return
		}
		ffmpeg_emit(job, out, FFmpegStreamEvent{finished: true}) or {}
	}
}

fn ffmpeg_live_run(job &FFmpegJob, url string, path string, target_ms i64, gpu ?FFmpegGPUProbe, out chan FFmpegStreamEvent) ! {
	$if windows && amd64 {
		if selected := gpu {
			choices := ffmpeg_dxgi_choices()!
			if !choices.contains(selected.choice()) {
				return error('選択した DXGI アダプターを一意に確認できません。設定で GPU を選び直してください。')
			}
		}
		tools := ffmpeg_tools(job, path)!
		input := ffmpeg_source_args()
		meta := run_ffmpeg_child(job, tools.ffprobe, ['-v', 'error', ...input, '-read_intervals',
			'%+3', '-show_packets', '-show_entries',
			'format=duration:packet=stream_index,pts_time,duration_time:stream=index,codec_type',
			'-of', 'json', url], 128 * 1024, 10 * time.second)!
		info := json2.decode[FFmpegInputInfo](meta)!
		origin, _ := ffmpeg_input_span(info)!
		duration := ffmpeg_source_us(info.format.duration, false)! / 1000
		if duration > 14_400_000 || target_ms < 0 || target_ms >= duration { return error('FFmpeg のシーク位置が範囲外です。') }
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
		ffmpeg_stream_platform(job, tools.ffmpeg, ffmpeg_stream_args(input, url, origin, target_ms, gpu), gpu, out)!
	}
}

fn ffmpeg_stream_args(input []string, url string, origin i64, target_ms i64, gpu ?FFmpegGPUProbe) []string {
	// Existing fMP4 HLS demuxers can land inside a fragment on input -ss.
	// Trimming decoded samples keeps the common timeline and the exact boundary.
	start := ffmpeg_seconds(origin + target_ms * 1000)
	shift := ffmpeg_seconds(origin)
	scale := 'trim=start=${start},setpts=PTS-(${shift})/TB,scale=640:360:force_original_aspect_ratio=decrease,pad=640:360:(ow-iw)/2:(oh-ih)/2,setsar=1'
	mut device := ['-hwaccel', 'none']
	mut verbosity := 'error'
	mut filters := scale
	if choice := gpu {
		verbosity = 'verbose'
		device = ['-nostats', '-noauto_conversion_filters', ...choice.input_args()]
		filters = '${ffmpeg_d3d11_readback},${scale},format=bgra'
	}
	return ['-nostdin', '-hide_banner', '-v', verbosity, '-xerror', '-copyts',
		...device, ...input, '-threads', '2', '-max_pixels', '8294400', '-i', url,
		'-map', '0:v:0', '-map', '0:a:0', '-vf', filters,
		'-af', 'aresample=48000,atrim=start=${start},asetpts=PTS-(${shift})/TB',
		'-filter_threads', '1', '-c:v', 'rawvideo', '-pix_fmt', 'bgra', '-threads:v', '1',
		'-fps_mode', 'passthrough', '-enc_time_base:v', 'filter', '-c:a', 'pcm_s16le', '-ac', '2',
		'-avoid_negative_ts', 'disabled', '-map_metadata', '-1', '-map_chapters', '-1',
		'-allow_raw_vfw', '1', '-cluster_time_limit', '100', '-live', '1', '-write_crc32', '0',
		'-flush_packets', '1', '-f', 'matroska', 'pipe:1']
}
