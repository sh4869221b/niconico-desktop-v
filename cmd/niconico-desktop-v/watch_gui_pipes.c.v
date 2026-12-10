module main

import os

$if windows {
	#include "@DIR/watch_gui_pipes.h"
	fn C.nico_gui_read_stdin(voidptr, u32) i32
	fn C.nico_gui_close_pipe(voidptr)
	fn C.nico_gui_write_stdout(voidptr, u32)
}

fn write_gui_watch_report(line string) {
	$if windows {
		packet := line + '\n'
		C.nico_gui_write_stdout(packet.str, u32(packet.len))
	}
}

fn read_gui_watch_input(mut buf []u8) !int {
	$if windows {
		count := C.nico_gui_read_stdin(buf.data, u32(buf.len))
		if count < 0 {
			return error('player pipe closed')
		}
		return int(count)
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
