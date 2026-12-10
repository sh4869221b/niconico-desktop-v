module playback

import os
import strings
import time

#flag windows -lole32
#flag windows -I @VMODROOT/modules/playback/native
#include "ffmpeg_child.h"

@[typedef]
struct C.NicoFfmpegChild {}

fn C.nico_ffmpeg_start(&C.NicoFfmpegChild, &u16, &u16, &u16, &u16, int, int) int
fn C.nico_ffmpeg_read_diagnostics(&C.NicoFfmpegChild, &u8, int) int
fn C.nico_ffmpeg_read_wait(&C.NicoFfmpegChild, u32) int
fn C.nico_ffmpeg_read_buffer(&C.NicoFfmpegChild) &u8
fn C.nico_ffmpeg_wait_exit(&C.NicoFfmpegChild, u32) int
fn C.nico_ffmpeg_read(&C.NicoFfmpegChild, &u8, int) int
fn C.nico_ffmpeg_status(&C.NicoFfmpegChild) int
fn C.nico_ffmpeg_success(&C.NicoFfmpegChild) int
fn C.nico_ffmpeg_end(&C.NicoFfmpegChild)

fn ffmpeg_win_arg(value string) string {
	mut out := strings.new_builder(value.len + 2)
	out.write_u8(`"`)
	mut slashes := 0
	for ch in value.bytes() {
		if ch == `\\` {
			slashes++
			continue
		}
		for _ in 0 .. (if ch == `"` { 2 * slashes + 1 } else { slashes }) {
			out.write_u8(`\\`)
		}
		out.write_u8(ch)
		slashes = 0
	}
	for _ in 0 .. 2 * slashes { out.write_u8(`\\`) }
	out.write_u8(`"`)
	return out.str()
}

fn start_ffmpeg_windows(executable string, args []string, event_driven bool, capture_diagnostics bool) !C.NicoFfmpegChild {
	mut command := ffmpeg_win_arg(executable)
	for arg in args { command += ' ' + ffmpeg_win_arg(arg) }
	mut environment := 'SystemRoot=' + os.getenv('SystemRoot')
	// to_wide stops at an embedded NUL so build the double-NUL terminator explicitly.
	mut block := []u16{}
	wide := environment.to_wide()
	unsafe {
		for i := 0; wide[i] != 0; i++ { block << wide[i] }
	}
	block << [u16(0), 0]
	mut child := C.NicoFfmpegChild{}
	if C.nico_ffmpeg_start(&child, executable.to_wide(), command.to_wide(),
		os.dir(executable).to_wide(), block.data, int(event_driven), int(capture_diagnostics)) != 1 {
		return error('FFmpeg の子プロセスを起動できません。')
	}
	return child
}

fn run_ffmpeg_platform(job &FFmpegJob, executable string, args []string, cap int,
	timeout time.Duration) !string {
	job.check()!
	mut child := start_ffmpeg_windows(executable, args, false, false)!
	defer { C.nico_ffmpeg_end(&child) }
	start := time.sys_mono_now()
	mut output := []u8{cap: 4096}
	mut chunk := []u8{len: 16 * 1024}
	for {
		job.check()!
		if time.sys_mono_now() - start >= u64(timeout) {
			return error('FFmpeg の子プロセスがタイムアウトしました。')
		}
		read := C.nico_ffmpeg_read(&child, chunk.data, chunk.len)
		if read < 0 || read > chunk.len || read > cap - output.len {
			return error('FFmpeg の出力を上限内で取得できません。')
		}
		output << chunk[..read]
		if read == 0 {
			status := C.nico_ffmpeg_status(&child)
			if status < 0 { return error('FFmpeg の終了を確認できません。') }
			if status == 0 {
				// After the process exits, the next read sees any final pipe bytes.
				last := C.nico_ffmpeg_read(&child, chunk.data, chunk.len)
				if last < 0 || last > chunk.len || last > cap - output.len {
					return error('FFmpeg の出力を上限内で取得できません。')
				}
				if last == 0 { break }
				output << chunk[..last]
			} else {
				time.sleep(5 * time.millisecond)
			}
		}
	}
	if C.nico_ffmpeg_success(&child) == 0 {
		return error('FFmpeg の子プロセスが異常終了しました。')
	}
	return output.bytestr()
}

const ffmpeg_pipe_eof = -2

fn ffmpeg_stream_platform(job &FFmpegJob, executable string, args []string, gpu ?FFmpegGPUProbe, out chan FFmpegStreamEvent) ! {
	job.check()!
	mut child := start_ffmpeg_windows(executable, args, true, gpu != none)!
	defer { C.nico_ffmpeg_end(&child) }
	mut pipe := FFmpegPipe{}
	mut last := time.sys_mono_now()
	mut eof := false
	mut diagnostics := []u8{cap: if gpu != none { 4096 } else { 0 }}
	mut adapter_checked := gpu == none
	for {
		job.check()!
		if gpu != none { drain_ffmpeg_diagnostics(&child, mut diagnostics)! }
		read := if eof { ffmpeg_pipe_eof } else { C.nico_ffmpeg_read_wait(&child, 10) }
		if read == ffmpeg_pipe_eof {
			eof = true
			status := C.nico_ffmpeg_wait_exit(&child, 10)
			if status < 0 { return error('FFmpeg の終了を確認できません。') }
			if status == 0 { break }
		} else if read < 0 || read > 64 * 1024 {
			return error('FFmpeg の出力を取得できません。')
		}
		if read <= 0 {
			if time.sys_mono_now() - last > u64(12 * time.second) {
				return error('FFmpeg のストリームがタイムアウトしました。')
			}
			continue
		}
		// append copies the bytes before the next read can reuse the native buffer.
		data := unsafe { C.nico_ffmpeg_read_buffer(&child).vbytes(read) }
		pipe.append(data)!
		for {
			sample := pipe.take()!
			if sample.lane == 0 { break }
			if !adapter_checked && sample.lane == 1 {
				gpu_choice := gpu or { return error('Missing D3D11VA adapter selection.') }
				drain_ffmpeg_diagnostics(&child, mut diagnostics)!
				if !gpu_choice.adapter_verified(diagnostics.bytestr()) {
					return error('D3D11VA did not confirm the requested DXGI adapter.')
				}
				adapter_checked = true
			}
			ffmpeg_emit(job, out, FFmpegStreamEvent{sample: sample})!
		}
		last = time.sys_mono_now()
	}
	if gpu != none && (!adapter_checked || C.nico_ffmpeg_success(&child) == 0) {
		return error('D3D11VA did not complete strict hardware-frame readback; CPU fallback is disabled.')
	}
	if C.nico_ffmpeg_success(&child) == 0 || pipe.at != pipe.data.len || pipe.video < 0 || pipe.audio < 0 {
		return error('FFmpeg のストリームが途中で終了しました。')
	}
}

fn drain_ffmpeg_diagnostics(child &C.NicoFfmpegChild, mut diagnostics []u8) ! {
	// Bounded and never logged. Retain enough startup/exit output to check the adapter.
	mut chunk := [4096]u8{}
	for {
		count := C.nico_ffmpeg_read_diagnostics(child, &chunk[0], chunk.len)
		if count < 0 || count > chunk.len || count > 128 * 1024 - diagnostics.len {
			return error('D3D11VA diagnostics exceeded the supported bound.')
		}
		if count == 0 { return }
		diagnostics << chunk[..count]
	}
}
