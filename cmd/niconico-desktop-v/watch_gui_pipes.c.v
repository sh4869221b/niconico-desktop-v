module main

import os
import strconv

$if windows && amd64 {
	#include "@DIR/watch_gui_pipes.h"
	fn C.nico_gui_start_process(&u16, &u32, &u32) voidptr
	fn C.nico_gui_process_alive(voidptr) bool
	fn C.nico_gui_process_read(voidptr, voidptr, u32) i32
	fn C.nico_gui_process_write(voidptr, voidptr, u32) u32
	fn C.nico_gui_process_close(voidptr) u32
	fn C.nico_gui_read_pipe(voidptr, voidptr, u32) i32
	fn C.nico_gui_close_pipe(voidptr)
	fn C.nico_gui_pipe_from_handle(u64) voidptr
	fn C.nico_gui_write_pipe(voidptr, voidptr, u32) u32
}

@[heap]
struct GuiWatchProcess {
	native voidptr
	pid u32
}

fn start_gui_watch_process() !&GuiWatchProcess {
	$if windows && amd64 {
		mut pid := u32(0)
		mut code := u32(0)
		native := C.nico_gui_start_process(os.executable().to_wide(), &pid, &code)
		if native == unsafe { nil } { return error_with_code('配信プレイヤーを開けませんでした。', int(code)) }
		return &GuiWatchProcess{native: native, pid: pid}
	} $else {
		return error('player process unavailable')
	}
}

fn (p &GuiWatchProcess) alive() bool {
	$if windows && amd64 {
		return C.nico_gui_process_alive(p.native)
	} $else {
		return false
	}
}

fn (p &GuiWatchProcess) write(packet string) u32 {
	$if windows && amd64 {
		return C.nico_gui_process_write(p.native, packet.str, u32(packet.len))
	} $else {
		return 1
	}
}

fn (p &GuiWatchProcess) read() !string {
	$if windows && amd64 {
		mut buf := []u8{len: 4096}
		count := C.nico_gui_process_read(p.native, buf.data, u32(buf.len))
		if count < 0 { return error('player pipe closed') }
		return buf[..count].bytestr()
	} $else {
		return error('player pipe unavailable')
	}
}

fn (p &GuiWatchProcess) close() u32 {
	$if windows && amd64 {
		return C.nico_gui_process_close(p.native)
	} $else {
		return 1
	}
}

fn gui_watch_child_pipe(argument string) !voidptr {
	$if windows && amd64 {
		if argument.len == 0 || argument.len > 20 { return error('invalid player pipe') }
		for digit in argument {
			if digit < `0` || digit > `9` { return error('invalid player pipe') }
		}
		value := strconv.parse_uint(argument, 10, 64)!
		pipe := C.nico_gui_pipe_from_handle(value)
		if pipe == unsafe { nil } { return error('invalid player pipe') }
		return pipe
	} $else {
		return error('player pipe unavailable')
	}
}

fn close_gui_watch_pipe(pipe voidptr) {
	$if windows && amd64 {
		if pipe != unsafe { nil } { C.nico_gui_close_pipe(pipe) }
	}
}

fn write_gui_watch_report(pipe voidptr, line string) u32 {
	$if windows && amd64 {
		packet := line + '\n'
		return C.nico_gui_write_pipe(pipe, packet.str, u32(packet.len))
	} $else {
		return 1
	}
}

fn read_gui_watch_pipe(pipe voidptr, mut buf []u8) !int {
	$if windows && amd64 {
		count := C.nico_gui_read_pipe(pipe, buf.data, u32(buf.len))
		if count < 0 { return error('player pipe closed') }
		return int(count)
	} $else {
		return error('player pipe unavailable')
	}
}
