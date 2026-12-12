module librarymodel

import os

#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>

fn C.open(&char, int, ...int) int
fn C.flock(int, int) int
fn C.write(int, voidptr, u32) int
fn C.fsync(int) int
fn C.rename(&char, &char) int

struct StoreLock {
	fd int
}

fn absent_file_error(err IError) bool {
	return err.code() == int(C.ENOENT)
}

fn try_lock(path string) !StoreLock {
	fd := C.open(&char(path.str), C.O_RDWR | C.O_CREAT | C.O_NOFOLLOW | C.O_CLOEXEC | C.O_NONBLOCK, 0o600)
	if fd < 0 {
		return LibraryError{ kind: .io }
	}
	info := os.lstat(path) or {
		os.fd_close(fd)
		return LibraryError{ kind: .io }
	}
	if info.get_filetype() != .regular {
		os.fd_close(fd)
		return LibraryError{ kind: .io }
	}
	if C.flock(fd, C.LOCK_EX | C.LOCK_NB) != 0 {
		code := C.errno
		os.fd_close(fd)
		kind := if code == C.EWOULDBLOCK || code == C.EAGAIN {
			ErrorKind.busy
		} else {
			ErrorKind.io
		}
		return LibraryError{ kind: kind }
	}
	return StoreLock{ fd: fd }
}

fn (guard StoreLock) release() {
	os.fd_close(guard.fd)
}

fn write_temporary(path string, data string) ! {
	fd := C.open(&char(path.str), C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_CLOEXEC, 0o600)
	if fd < 0 {
		return LibraryError{ kind: .io }
	}
	written := C.write(fd, data.str, u32(data.len)) == data.len
	flushed := written && C.fsync(fd) == 0
	closed := os.fd_close(fd) == 0
	if !flushed || !closed {
		os.rm(path) or {}
		return LibraryError{ kind: .io }
	}
}

fn replace_file(temp string, target string) ! {
	if C.rename(&char(temp.str), &char(target.str)) != 0 {
		return LibraryError{ kind: .io }
	}
}
