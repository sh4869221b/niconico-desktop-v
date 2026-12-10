module main

import media

$if windows {
	#include <windows.h>
	#include <psapi.h>

	@[typedef]
	struct C.BY_HANDLE_FILE_INFORMATION {
		dwFileAttributes u32
		nNumberOfLinks   u32
	}

	@[typedef]
	struct C.LARGE_INTEGER {
	mut:
		QuadPart i64
	}

	@[typedef]
	struct C.GROUP_AFFINITY {
		Mask  u64
		Group u16
	}

	@[typedef]
	struct C.SYSTEM_LOGICAL_PROCESSOR_INFORMATION {
		ProcessorMask u64
		Relationship  u32
	}

	@[typedef]
	struct C.PROCESS_MEMORY_COUNTERS {
	mut:
		cb                 u32
		PeakWorkingSetSize u64
	}

	fn C.GetFileType(voidptr) u32
	fn C.GetFileSizeEx(voidptr, &C.LARGE_INTEGER) i32
	fn C.SetFilePointerEx(voidptr, C.LARGE_INTEGER, voidptr, u32) i32
	fn C.GetActiveProcessorGroupCount() u16
	fn C.GetProcessAffinityMask(voidptr, &u64, &u64) i32
	fn C.GetLogicalProcessorInformation(&C.SYSTEM_LOGICAL_PROCESSOR_INFORMATION, &C.DWORD) i32
	fn C.GetCurrentThread() voidptr
	fn C.SetThreadAffinityMask(voidptr, u64) u64
	fn C.GetThreadGroupAffinity(voidptr, &C.GROUP_AFFINITY) i32
	fn C.GetCurrentProcessorNumber() u32
	fn C.GetThreadTimes(voidptr, &C._FILETIME, &C._FILETIME, &C._FILETIME, &C._FILETIME) i32
	fn C.CreateWaitableTimerExW(voidptr, voidptr, u32, u32) voidptr
	fn C.SetWaitableTimer(voidptr, &C.LARGE_INTEGER, i32, voidptr, voidptr, i32) i32
	fn C.K32GetProcessMemoryInfo(voidptr, &C.PROCESS_MEMORY_COUNTERS, u32) bool

	fn indexed_windows_size(handle voidptr) i64 {
		mut size := C.LARGE_INTEGER{}
		return if C.GetFileSizeEx(handle, &size) != 0 { size.QuadPart } else { -1 }
	}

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
		wide := path.to_wide()
		defer { unsafe { free(wide) } }
		handle := C.CreateFileW(wide, C.GENERIC_READ, C.FILE_SHARE_READ, unsafe { nil },
			C.OPEN_EXISTING, C.FILE_FLAG_OPEN_REPARSE_POINT, unsafe { nil })
		if handle == C.INVALID_HANDLE_VALUE {
			return error('could not pin bounded Windows indexed file')
		}
		mut keep := false
		defer { if !keep { C.CloseHandle(handle) } }
		mut info := C.BY_HANDLE_FILE_INFORMATION{}
		check(C.GetFileType(handle) == C.FILE_TYPE_DISK
			&& C.GetFileInformationByHandle(handle, voidptr(&info)) != 0 && info.nNumberOfLinks == 1
			&& info.dwFileAttributes & u32(C.FILE_ATTRIBUTE_DIRECTORY | C.FILE_ATTRIBUTE_REPARSE_POINT) == 0,
			'indexed source is not a bounded regular Windows file')!
		size := indexed_windows_size(handle)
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
		check(indexed_windows_size(f.handle) == f.size, 'indexed source changed during read')!
	}

	fn (f &IndexedFile) close() {
		C.CloseHandle(f.handle)
	}

	fn (mut f IndexedFile) read_at(offset int, len int, limit int) ![]u8 {
		check(offset >= 0 && len > 0 && len <= limit && offset <= f.size - len,
			'indexed read outside bounded range')!
		mut bytes := []u8{len: len}
		where := C.LARGE_INTEGER{ QuadPart: i64(offset) }
		mut got := C.DWORD(0)
		check(C.SetFilePointerEx(f.handle, where, unsafe { nil }, C.FILE_BEGIN) != 0
			&& C.ReadFile(f.handle, bytes.data, C.DWORD(len), &got, unsafe { nil })
			&& u32(got) == u32(len), 'indexed file ended before requested range')!
		if len > f.peak_read {
			f.peak_read = len
		}
		return bytes
	}

	fn pace_cpu_pair() ! {
		mut records := []C.SYSTEM_LOGICAL_PROCESSOR_INFORMATION{len: 128}
		mut size := C.DWORD(records.len * int(sizeof(C.SYSTEM_LOGICAL_PROCESSOR_INFORMATION)))
		mut allowed := u64(0)
		mut system := u64(0)
		check(C.GetActiveProcessorGroupCount() == 1
			&& C.GetProcessAffinityMask(C.GetCurrentProcess(), &allowed, &system) != 0
			&& C.GetLogicalProcessorInformation(records.data, &size) != 0,
			'guest core topology unavailable')!
		count := int(size) / int(sizeof(C.SYSTEM_LOGICAL_PROCESSOR_INFORMATION))
		mut masks := []u64{cap: 64}
		for record in records[..count] {
			if record.Relationship == u32(C.RelationProcessorCore) && record.ProcessorMask & allowed != 0 {
				masks << (record.ProcessorMask & allowed)
			}
		}
		check(masks.len >= 2, 'two distinct guest-visible cores unavailable')!
		mut first := -1
		for cpu in 0 .. 64 {
			bit := u64(1) << cpu
			mut at := -1
			for index, mask in masks {
				if mask & bit != 0 {
					at = index
					break
				}
			}
			if at == -1 { continue }
			if first < 0 {
				first = cpu
				masks.delete(at)
			} else {
				println('video_cpu=${first} audio_cpu=${cpu} guest_distinct_cores=1')
				return
			}
		}
		return error('two distinct guest-visible cores unavailable')
	}

	fn pace_pin(cpu int) ! {
		if cpu < 0 { return }
		check(cpu < 64 && C.GetActiveProcessorGroupCount() == 1, 'unsupported Windows processor group')!
		worker := C.GetCurrentThread()
		wanted := u64(1) << cpu
		mut actual := C.GROUP_AFFINITY{}
		check(C.SetThreadAffinityMask(worker, wanted) != 0
			&& C.GetThreadGroupAffinity(worker, &actual) != 0 && actual.Group == 0
			&& actual.Mask == wanted && C.GetCurrentProcessorNumber() == u32(cpu),
			'cannot verify worker CPU affinity')!
	}

	fn pace_filetime(t C._FILETIME) u64 {
		return (u64(t.dwHighDateTime) << 32) | u64(t.dwLowDateTime)
	}

	fn pace_thread_ns() i64 {
		mut created := C._FILETIME{}
		mut exited := C._FILETIME{}
		mut kernel := C._FILETIME{}
		mut user := C._FILETIME{}
		if C.GetThreadTimes(C.GetCurrentThread(), &created, &exited, &kernel, &user) == 0 {
			panic('worker CPU clock unavailable')
		}
		return i64((pace_filetime(kernel) + pace_filetime(user)) * 100)
	}

	// GetThreadTimes is used for worker totals. The accounting granularity
	// may be coarser than a single AU, so only its wall clock is reported.
	fn pace_sample_cpu() i64 { return 0 }

	fn pace_timer() !voidptr {
		// CREATE_WAITABLE_TIMER_HIGH_RESOLUTION on Windows 10 1803+.
		timer := C.CreateWaitableTimerExW(unsafe { nil }, unsafe { nil }, 0x2,
			C.TIMER_MODIFY_STATE | C.SYNCHRONIZE)
		check(timer != unsafe { nil }, 'high-resolution waitable timer unavailable')!
		return timer
	}

	fn pace_close_timer(timer voidptr) {
		C.CloseHandle(timer)
	}

	fn pace_sleep(timer voidptr, ns i64) ! {
		due := C.LARGE_INTEGER{ QuadPart: -((ns + 99) / 100) }
		check(C.SetWaitableTimer(timer, &due, 0, unsafe { nil }, unsafe { nil }, 0) != 0
			&& C.WaitForSingleObject(timer, -1) == C.WAIT_OBJECT_0, 'waitable timer failed')!
	}

	fn pace_rss() ! {
		mut counters := C.PROCESS_MEMORY_COUNTERS{}
		counters.cb = u32(sizeof(counters))
		check(C.K32GetProcessMemoryInfo(C.GetCurrentProcess(), &counters, counters.cb)
			&& counters.PeakWorkingSetSize > 0, 'peak working set unavailable')!
		println('peak_rss_KiB=${counters.PeakWorkingSetSize / 1024}')
	}
}
