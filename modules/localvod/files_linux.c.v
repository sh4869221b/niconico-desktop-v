module localvod

import os

#include <fcntl.h>
#include <linux/magic.h>
#include <linux/openat2.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/vfs.h>

struct C.open_how {
	flags   u64
	resolve u64
}

struct C.statfs {
	f_type i64
}

fn C.openat(int, &char, int) int

fn C.fstat(int, &C.stat) int

fn C.fstatfs(int, &C.statfs) int

fn open_path(fd int, path string, flags int, resolution u64) !int {
	how := C.open_how{
		flags:   u64(flags)
		resolve: resolution
	}
	result := unsafe {
		C.syscall(C.SYS_openat2, voidptr(isize(fd)), voidptr(path.str), &how,
			voidptr(sizeof(C.open_how)))
	}
	if result < 0 {
		return error('ローカル素材を安全に開けません。Linux の openat2 とリンクのないパスが必要です。 (${os.get_error_msg(C.errno)})')
	}
	return result
}

fn filesystem(fd int) !i64 {
	mut fs := C.statfs{}
	if C.fstatfs(fd, &fs) != 0 {
		return error('ローカル素材のファイルシステムを確認できません。')
	}
	return fs.f_type
}

fn open_linux(path string) !&Source {
	parent, master := master_path(path)!
	nofollow := u64(C.RESOLVE_NO_SYMLINKS | C.RESOLVE_NO_MAGICLINKS)
	fd := open_path(C.AT_FDCWD, parent, C.O_PATH | C.O_DIRECTORY | C.O_CLOEXEC, nofollow)!
	kind := filesystem(fd) or {
		C.close(fd)
		return err
	}
	// Keep support to common local filesystems. RESOLVE_NO_XDEV also
	// blocks nested mount and bind-mount crossings below the selected root.
	if kind !in [i64(C.EXT4_SUPER_MAGIC), i64(C.TMPFS_MAGIC), i64(C.OVERLAYFS_SUPER_MAGIC),
		i64(C.BTRFS_SUPER_MAGIC), i64(C.XFS_SUPER_MAGIC)] {
		C.close(fd)
		return error('対応するローカルファイルシステム上で素材を選択してください。')
	}
	proc_fd := open_proc(nofollow) or {
		C.close(fd)
		return err
	}
	return &Source{
		fd:      fd
		proc_fd: proc_fd
		master:  master
	}
}

fn open_proc(nofollow u64) !int {
	root := open_path(C.AT_FDCWD, '/proc', C.O_PATH | C.O_DIRECTORY | C.O_CLOEXEC, nofollow)!
	defer { C.close(root) }
	if (filesystem(root) or { 0 }) != i64(C.PROC_SUPER_MAGIC) {
		return error('ローカル素材の安全な読み込みにプロセスの procfs が必要です。')
	}
	// The kernel-generated self link selects this process even if procfs
	// uses a different PID namespace. Do not cross any mount under procfs.
	return open_path(root, 'self/fd', C.O_PATH | C.O_DIRECTORY | C.O_CLOEXEC,
		u64(C.RESOLVE_BENEATH) | u64(C.RESOLVE_NO_MAGICLINKS) | u64(C.RESOLVE_NO_XDEV))
}

fn (src Source) read_linux(path string, limit int) ![]u8 {
	// O_PATH lets us reject non-regular inodes without opening a device or
	// blocking on a FIFO. Open the pinned regular inode through kernel procfs,
	// never by resolving the user path a second time.
	pin := open_path(src.fd, path, C.O_PATH | C.O_CLOEXEC,
		u64(C.RESOLVE_BENEATH) | u64(C.RESOLVE_NO_SYMLINKS) | u64(C.RESOLVE_NO_MAGICLINKS) | u64(C.RESOLVE_NO_XDEV))!
	defer { C.close(pin) }
	mut st := C.stat{}
	if C.fstat(pin, &st) != 0 || st.st_mode & u32(C.S_IFMT) != u32(C.S_IFREG) || st.st_nlink != 1
		|| st.st_size == 0 || st.st_size > u64(limit) {
		return error('ローカル素材は上限内の通常ファイルである必要があります。')
	}
	number := pin.str()
	fd := C.openat(src.proc_fd, &char(number.str), C.O_RDONLY | C.O_CLOEXEC)
	if fd < 0 {
		return error('ローカル素材を読み込めません。')
	}
	defer { C.close(fd) }
	mut reopened := C.stat{}
	if C.fstat(fd, &reopened) != 0 || reopened.st_dev != st.st_dev || reopened.st_ino != st.st_ino
		|| reopened.st_nlink != 1 || reopened.st_size != st.st_size {
		return error('ローカル素材が読み込み前に変わりました。')
	}
	mut data := []u8{len: int(st.st_size)}
	mut offset := 0
	for offset < data.len {
		n := C.read(fd, unsafe { &u8(data.data) + offset }, usize(data.len - offset))
		if n <= 0 {
			return error('ローカル素材を最後まで読み込めません。')
		}
		offset += int(n)
	}
	mut surplus := u8(0)
	if C.read(fd, &surplus, 1) != 0 {
		return error('読み込み中にローカル素材のサイズが変わりました。')
	}
	return data
}
