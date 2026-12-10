module main

import media

$if windows {
	#flag -I @VMODROOT/tests/standard_vod/probe
	#include "paced_windows.h"

	fn C.nico_pace_open(&u16) voidptr
	fn C.nico_pace_file_size(voidptr) i64
	fn C.nico_pace_read(voidptr, i64, voidptr, u32) int
	fn C.nico_pace_close(voidptr)
	fn C.nico_pace_pair() int
	fn C.nico_pace_pin(int) int
	fn C.nico_pace_thread_ns() i64
	fn C.nico_pace_timer() voidptr
	fn C.nico_pace_wait(voidptr, i64) int
	fn C.nico_pace_rss_kib() u64

	struct IndexedFile {
		handle  voidptr
		size    int
		request IndexedRequest
	mut:
		moof_base  int
		moof_bytes int
		spans      []media.DiagnosticVideoSpan
		next       int
		peak_read  int
	}

	fn open_indexed_file(path string, request IndexedRequest, track media.Track) !IndexedFile {
		handle := C.nico_pace_open(path.to_wide())
		if handle == unsafe { nil } {
			return error('could not pin bounded Windows indexed file')
		}
		mut keep := false
		defer { if !keep { C.nico_pace_close(handle) } }
		size := C.nico_pace_file_size(handle)
		check(size >= 8 && size <= max_indexed_file, 'invalid indexed source size')!
		mut file := IndexedFile{ handle: handle, size: int(size), request: request }
		file.index(track)!
		keep = true
		return file
	}

	fn (f &IndexedFile) extent() int {
		return f.size
	}

	fn (f &IndexedFile) verify() ! {
		check(C.nico_pace_file_size(f.handle) == f.size, 'indexed source changed during read')!
	}

	fn (f &IndexedFile) close() {
		C.nico_pace_close(f.handle)
	}

	fn (mut f IndexedFile) read_at(offset int, len int, limit int) ![]u8 {
		check(offset >= 0 && len > 0 && len <= limit && offset <= f.size - len,
			'indexed read outside bounded range')!
		mut bytes := []u8{len: len}
		check(C.nico_pace_read(f.handle, i64(offset), bytes.data, u32(len)) != 0,
			'indexed file ended before requested range')!
		if len > f.peak_read {
			f.peak_read = len
		}
		return bytes
	}

	fn pace_cpu_pair() ! {
		pair := C.nico_pace_pair()
		check(pair >= 0, 'two distinct guest-visible cores unavailable')!
		println('video_cpu=${pair / 64} audio_cpu=${pair % 64} guest_distinct_cores=1')
	}

	fn pace_pin(cpu int) ! {
		if cpu >= 0 {
			check(C.nico_pace_pin(cpu) != 0, 'cannot verify worker CPU affinity')!
		}
	}

	fn pace_thread_ns() i64 {
		value := C.nico_pace_thread_ns()
		if value < 0 { panic('worker CPU clock unavailable') }
		return value
	}

	// GetThreadTimes is used for worker totals. The accounting granularity
	// may be coarser than a single AU, so only its wall clock is reported.
	fn pace_sample_cpu() i64 { return 0 }

	fn pace_timer() !voidptr {
		timer := C.nico_pace_timer()
		check(timer != unsafe { nil }, 'high-resolution waitable timer unavailable')!
		return timer
	}

	fn pace_close_timer(timer voidptr) {
		C.nico_pace_close(timer)
	}

	fn pace_sleep(timer voidptr, ns i64) ! {
		check(C.nico_pace_wait(timer, ns) != 0, 'waitable timer failed')!
	}

	fn pace_rss() ! {
		rss := C.nico_pace_rss_kib()
		check(rss > 0, 'peak working set unavailable')!
		println('peak_rss_KiB=${rss}')
	}
}
