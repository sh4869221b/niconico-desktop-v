module main

import os

$if windows {
	#include "@DIR/watch_gui_pipes.h"
	fn C.nico_gui_read_pipe(voidptr, voidptr, u32) i32
	fn C.nico_gui_close_pipe(voidptr)
	fn C.nico_gui_duplicate_standard_pipe(u32) voidptr
	fn C.nico_gui_write_pipe(voidptr, voidptr, u32) u32
}

fn gui_watch_child_pipe(input bool) voidptr {
	$if windows {
		return C.nico_gui_duplicate_standard_pipe(if input { u32(C.STD_INPUT_HANDLE) } else { u32(C.STD_OUTPUT_HANDLE) })
	} $else {
		return unsafe { nil }
	}
}

fn close_gui_watch_pipe(pipe voidptr) {
	$if windows {
		if pipe != unsafe { nil } { C.nico_gui_close_pipe(pipe) }
	}
}

fn write_gui_watch_report(pipe voidptr, line string) u32 {
	$if windows {
		packet := line + '\n'
		return C.nico_gui_write_pipe(pipe, packet.str, u32(packet.len))
	} $else {
		return 1
	}
}

fn read_gui_watch_pipe(pipe voidptr, mut buf []u8) !int {
	$if windows {
		count := C.nico_gui_read_pipe(pipe, buf.data, u32(buf.len))
		if count < 0 {
			return error('player pipe closed')
		}
		return int(count)
	} $else {
		return error('player pipe unavailable')
	}
}

fn read_gui_watch_report(process &os.Process) !string {
	$if windows {
		data := unsafe { &os.WProcess(process.wdata) }
		mut buf := []u8{len: 4096}
		count := read_gui_watch_pipe(data.child_stdout_read, mut buf)!
		return buf[..count].bytestr()
	} $else {
		return error('player pipe unavailable')
	}
}

// V 0.5.3 wait closes the process handles and the child pipe ends. The catalog
// owns the remaining three ends and releases them here.
fn close_gui_watch_input(mut process os.Process) {
	$if windows {
		mut data := unsafe { &os.WProcess(process.wdata) }
		if data != unsafe { nil } && data.child_stdin_write != unsafe { nil } {
			C.nico_gui_close_pipe(data.child_stdin_write)
			data.child_stdin_write = unsafe { nil }
		}
	}
}

fn close_gui_watch_pipes(mut process os.Process) {
	close_gui_watch_input(mut process)
	$if windows {
		mut data := unsafe { &os.WProcess(process.wdata) }
		if data == unsafe { nil } { return }
		if data.child_stdout_read != unsafe { nil } {
			C.nico_gui_close_pipe(data.child_stdout_read)
			data.child_stdout_read = unsafe { nil }
		}
		if data.child_stderr_read != unsafe { nil } {
			C.nico_gui_close_pipe(data.child_stderr_read)
			data.child_stderr_read = unsafe { nil }
		}
	}
}
