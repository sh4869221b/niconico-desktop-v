module librarymodel

import os

#include <errno.h>
#include <windows.h>

fn C.CreateFileW(&u16, u32, u32, voidptr, u32, u32, voidptr) voidptr
fn C.GetLastError() u32
fn C.CloseHandle(voidptr) bool
fn C.WriteFile(voidptr, voidptr, u32, &u32, voidptr) bool
fn C.FlushFileBuffers(voidptr) bool
fn C.MoveFileExW(&u16, &u16, u32) bool

struct StoreLock {
	handle voidptr
}

fn absent_file_error(err IError) bool {
	return err.code() == int(C.ENOENT)
}

fn try_lock(path string) !StoreLock {
	if os.is_link(path) {
		return LibraryError{ kind: .io }
	}
	wide := path.to_wide()
	defer { unsafe { free(wide) } }
	handle := C.CreateFileW(wide, C.GENERIC_READ | C.GENERIC_WRITE, 0, unsafe { nil },
		C.OPEN_ALWAYS, C.FILE_ATTRIBUTE_NORMAL, unsafe { nil })
	if handle == voidptr(-1) {
		kind := if C.GetLastError() == C.ERROR_SHARING_VIOLATION {
			ErrorKind.busy
		} else {
			ErrorKind.io
		}
		return LibraryError{ kind: kind }
	}
	return StoreLock{ handle: handle }
}

fn (guard StoreLock) release() {
	C.CloseHandle(guard.handle)
}

fn write_temporary(path string, data string) ! {
	wide := path.to_wide()
	defer { unsafe { free(wide) } }
	handle := C.CreateFileW(wide, C.GENERIC_WRITE, 0, unsafe { nil }, C.CREATE_NEW,
		C.FILE_ATTRIBUTE_NORMAL, unsafe { nil })
	if handle == voidptr(-1) {
		return LibraryError{ kind: .io }
	}
	mut count := u32(0)
	written := C.WriteFile(handle, data.str, u32(data.len), &count, unsafe { nil })
	flushed := written && count == data.len && C.FlushFileBuffers(handle)
	closed := C.CloseHandle(handle)
	if !flushed || !closed {
		os.rm(path) or {}
		return LibraryError{ kind: .io }
	}
}

fn replace_file(temp string, target string) ! {
	source := temp.to_wide()
	destination := target.to_wide()
	defer {
		unsafe {
			free(source)
			free(destination)
		}
	}
	if !C.MoveFileExW(source, destination, C.MOVEFILE_REPLACE_EXISTING | C.MOVEFILE_WRITE_THROUGH) {
		return LibraryError{ kind: .io }
	}
}
