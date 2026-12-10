module main

import media

$if linux {
	#include <fcntl.h>
	#include <sys/stat.h>
	#include <unistd.h>

	struct C.statx_timestamp {
		tv_sec  i64
		tv_nsec u32
	}

	struct C.statx {
		stx_mask      u32
		stx_mode      u16
		stx_ino       u64
		stx_size      u64
		stx_nlink     u32
		stx_dev_major u32
		stx_dev_minor u32
		stx_mtime     C.statx_timestamp
		stx_ctime     C.statx_timestamp
	}

	fn C.statx(int, &char, int, u32, &C.statx) int
	fn C.pread(int, voidptr, uint, i64) i64

	struct IndexedFileStamp {
		size  u64
		inode u64
		major u32
		minor u32
		mtime i64
		mns   u32
		ctime i64
		cns   u32
	}

	fn indexed_stamp(fd int, path string, flags int) !IndexedFileStamp {
		mut st := C.statx{}
		fields := u32(C.STATX_BASIC_STATS)
		if C.statx(fd, &char(path.str), flags, fields, &st) != 0 || st.stx_mask & fields != fields
			|| st.stx_mode & u16(C.S_IFMT) != u16(C.S_IFREG) || st.stx_nlink != 1
			|| st.stx_size < 8 || st.stx_size > max_indexed_file {
			return error('indexed source is not a bounded regular file')
		}
		return IndexedFileStamp{st.stx_size, st.stx_ino, st.stx_dev_major, st.stx_dev_minor, st.stx_mtime.tv_sec, st.stx_mtime.tv_nsec, st.stx_ctime.tv_sec, st.stx_ctime.tv_nsec}
	}

	struct IndexedFile {
		fd      int
		path    string
		stamp   IndexedFileStamp
		request IndexedRequest
	mut:
		moof_base  int
		moof_bytes int
		spans      []media.DiagnosticVideoSpan
		next       int
		peak_read  int
	}

	fn (f &IndexedFile) verify() ! {
		if indexed_stamp(f.fd, '', C.AT_EMPTY_PATH)! != f.stamp
			|| indexed_stamp(C.AT_FDCWD, f.path, C.AT_SYMLINK_NOFOLLOW)! != f.stamp {
			return error('indexed source changed during read')
		}
	}

	fn (mut f IndexedFile) read_at(offset int, len int, limit int) ![]u8 {
		if offset < 0 || len <= 0 || len > limit || offset > int(f.stamp.size) - len {
			return error('indexed read outside bounded range')
		}
		f.verify()!
		mut bytes := []u8{len: len}
		mut got := 0
		for got < len {
			count := unsafe { C.pread(f.fd, &u8(bytes.data) + got, uint(len - got), i64(offset + got)) }
			if count <= 0 {
				return error('indexed file ended before requested range')
			}
			got += int(count)
		}
		f.verify()!
		if len > f.peak_read {
			f.peak_read = len
		}
		return bytes
	}

	fn open_indexed_file(path string, request IndexedRequest, track media.Track) !IndexedFile {
		pin := C.open(&char(path.str), C.O_PATH | C.O_NOFOLLOW | C.O_CLOEXEC)
		if pin < 0 {
			return error('could not pin indexed source')
		}
		defer { C.close(pin) }
		stamp := indexed_stamp(pin, '', C.AT_EMPTY_PATH)!
		pinned_path := '/proc/self/fd/${pin}'
		fd := C.open(&char(pinned_path.str), C.O_RDONLY | C.O_CLOEXEC)
		if fd < 0 {
			return error('could not read pinned indexed source')
		}
		mut keep := false
		defer {
			if !keep {
				C.close(fd)
			}
		}
		mut file := IndexedFile{ fd: fd, path: path, stamp: stamp, request: request }
		file.index(track)!
		keep = true
		return file
	}

	fn (f &IndexedFile) extent() int {
		return int(f.stamp.size)
	}

	fn (f &IndexedFile) close() {
		C.close(f.fd)
	}
}
