module localvod

#flag windows -lntdll
#include <windows.h>
#include <winternl.h>

@[typedef]
struct C.UNICODE_STRING {
	Length        u16
	MaximumLength u16
	Buffer        &u16
}

@[typedef]
struct C.OBJECT_ATTRIBUTES {
	Length        u32
	RootDirectory voidptr
	ObjectName    &C.UNICODE_STRING
	Attributes    u32
}

@[typedef]
struct C.IO_STATUS_BLOCK {}

@[typedef]
struct C.BY_HANDLE_FILE_INFORMATION {
	dwFileAttributes u32
	nFileSizeHigh    u32
	nFileSizeLow     u32
	nNumberOfLinks   u32
}

@[typedef]
struct C.FILE_STANDARD_INFO {
	DeletePending u8
}

struct WindowsDeviceInfo {
mut:
	kind  u32
	flags u32
}

fn C.QueryDosDeviceW(&u16, &u16, u32) u32
fn C.NtCreateFile(&voidptr, u32, &C.OBJECT_ATTRIBUTES, &C.IO_STATUS_BLOCK, voidptr, u32, u32, u32, u32, voidptr, u32) i32
fn C.NtQueryVolumeInformationFile(voidptr, &C.IO_STATUS_BLOCK, voidptr, u32, int) i32
fn C.GetVolumeInformationByHandleW(voidptr, &u16, u32, &u32, &u32, &u32, &u16, u32) bool
fn C.GetFinalPathNameByHandleW(voidptr, &u16, u32, u32) u32
fn C.GetFileInformationByHandle(voidptr, voidptr) i32
fn C.GetFileInformationByHandleEx(voidptr, int, voidptr, u32) bool
fn C.GetFileType(voidptr) u32
fn C.CloseHandle(voidptr) bool
fn C.ReadFile(voidptr, voidptr, u32, voidptr, voidptr) bool

fn win_drive_volume(drive string) !string {
	wide := drive.to_wide()
	defer { unsafe { free(wide) } }
	mut buf := [512]u16{}
	n := C.QueryDosDeviceW(wide, &buf[0], buf.len)
	if n < 2 || n > buf.len {
		return error(path_error)
	}
	return windows_volume_name(unsafe { string_from_wide(&buf[0]) })
}

fn win_open_relative(parent voidptr, name string, directory bool) !voidptr {
	// All input to this function is already validated ASCII. Only the
	// kernel volume root is opened by absolute name, before any user path.
	mut wide := name.to_wide()
	defer { unsafe { free(wide) } }
	mut native_name := C.UNICODE_STRING{
		Length:        u16(name.len * 2)
		MaximumLength: u16((name.len + 1) * 2)
		Buffer:        wide
	}
	attrs := C.OBJECT_ATTRIBUTES{
		Length:        u32(sizeof(C.OBJECT_ATTRIBUTES))
		RootDirectory: parent
		ObjectName:    &native_name
		Attributes:    u32(C.OBJ_CASE_INSENSITIVE) | u32(C.OBJ_DONT_REPARSE)
	}
	kind := if directory { u32(C.FILE_DIRECTORY_FILE) } else { u32(C.FILE_NON_DIRECTORY_FILE) }
	rights := if directory {
		u32(C.FILE_LIST_DIRECTORY) | u32(C.FILE_TRAVERSE)
	} else {
		u32(C.FILE_READ_DATA)
	}
	share := if directory {
		u32(C.FILE_SHARE_READ) | u32(C.FILE_SHARE_WRITE)
	} else {
		u32(C.FILE_SHARE_READ)
	}
	mut handle := unsafe { nil }
	mut status := C.IO_STATUS_BLOCK{}
	result := C.NtCreateFile(&handle, rights | u32(C.FILE_READ_ATTRIBUTES) | u32(C.SYNCHRONIZE),
		&attrs, &status, unsafe { nil }, 0, share, C.FILE_OPEN,
		kind | u32(C.FILE_OPEN_REPARSE_POINT) | u32(C.FILE_SYNCHRONOUS_IO_NONALERT),
		unsafe { nil }, 0)
	if result != 0 || handle == unsafe { nil } {
		if handle != unsafe { nil } {
			C.CloseHandle(handle)
		}
		return error('Windows のローカル素材を安全に開けません。')
	}
	return handle
}

fn win_stat(handle voidptr, directory bool, path string) !C.BY_HANDLE_FILE_INFORMATION {
	mut meta := C.BY_HANDLE_FILE_INFORMATION{}
	mut standard := C.FILE_STANDARD_INFO{}
	// Include the recall flags so an on-demand placeholder cannot trigger
	// fetching when a payload is read. Neither type of handle permits a
	// reparse point. All checks are on the already-open object.
	forbidden := u32(C.FILE_ATTRIBUTE_REPARSE_POINT) | u32(C.FILE_ATTRIBUTE_OFFLINE) | u32(C.FILE_ATTRIBUTE_DEVICE) | u32(0x00040000) | u32(0x00400000)
	if C.GetFileType(handle) != C.FILE_TYPE_DISK
		|| C.GetFileInformationByHandle(handle, voidptr(&meta)) == 0
		|| !C.GetFileInformationByHandleEx(handle, C.FileStandardInfo, &standard, u32(sizeof(C.FILE_STANDARD_INFO)))
		|| standard.DeletePending != 0 || meta.dwFileAttributes & forbidden != 0
		|| (meta.dwFileAttributes & u32(C.FILE_ATTRIBUTE_DIRECTORY) != 0) != directory {
		return error('通常ファイルまたはリンクのないディレクトリが必要です。')
	}
	// Reject short-name or case aliases and confirm the resulting handle
	// refers to the expected location. This string is never used to reopen.
	mut actual := [4096]u16{}
	n := C.GetFinalPathNameByHandleW(handle, &actual[0], actual.len, C.VOLUME_NAME_NT)
	if n == 0 || n >= actual.len
		|| unsafe { string_from_wide2(&actual[0], int(n)) }.trim_string_right('\\') != path {
		return error(path_error)
	}
	return meta
}

fn win_local_ntfs(root voidptr) ! {
	mut status := C.IO_STATUS_BLOCK{}
	mut device := WindowsDeviceInfo{}
	// FILE_DEVICE_DISK / FILE_DEVICE_DISK_FILE_SYSTEM, excluding remote
	// and removable media (DEVICE_OBJECT characteristics).
	if C.NtQueryVolumeInformationFile(root, &status, &device, u32(sizeof(WindowsDeviceInfo)), C.FileFsDeviceInformation) != 0
		|| device.kind !in [u32(7), u32(8)] || device.flags & 0x11 != 0 {
		return error('Windows のローカルディスクを確認できません。')
	}
	mut fs := [32]u16{}
	if !C.GetVolumeInformationByHandleW(root, unsafe { nil }, 0, unsafe { nil }, unsafe { nil }, unsafe { nil }, &fs[0], fs.len)
		|| unsafe { string_from_wide(&fs[0]) } != 'NTFS' {
		return error('Windows ローカル再生には NTFS が必要です。')
	}
}

fn close_win_dirs(handles []voidptr) {
	for i := handles.len - 1; i >= 0; i-- {
		C.CloseHandle(handles[i])
	}
}

fn win_directory(parent voidptr, name string, path string) !voidptr {
	handle := win_open_relative(parent, name, true)!
	win_stat(handle, true, path) or {
		C.CloseHandle(handle)
		return err
	}
	return handle
}

fn open_windows(path string) !&Source {
	return win_open_source(path, '.m3u8')
}

// Media Foundation receives these bytes rather than a path it could reopen.
pub fn read_mp4(path string) ![]u8 {
	mut source := win_open_source(path, '.mp4')!
	defer { source.close() }
	return source.read_windows(source.master, 64 * 1024 * 1024)
}

fn win_open_source(path string, extension string) !&Source {
	drive, parts, master := windows_media_path(path, extension)!
	mut root := win_drive_volume(drive)!
	volume := win_directory(unsafe { nil }, root + '\\', root)!
	win_local_ntfs(volume) or {
		C.CloseHandle(volume)
		return err
	}
	mut handles := [volume]
	for part in parts {
		root += '\\' + part
		handle := win_directory(handles.last(), part, root) or {
			close_win_dirs(handles)
			return err
		}
		handles << handle
	}
	return &Source{
		win_dirs: handles
		win_root: root
		master:   master
	}
}

fn (src Source) read_windows(path string, limit int) ![]u8 {
	parts := path.split('/')
	if parts.len > 64 {
		return error(path_error)
	}
	for part in parts {
		windows_part(part)!
	}
	mut ancestors := []voidptr{cap: parts.len - 1}
	defer { close_win_dirs(ancestors) }
	mut parent := src.win_dirs.last()
	mut full := src.win_root
	for part in parts[..parts.len - 1] {
		full += '\\' + part
		parent = win_directory(parent, part, full)!
		ancestors << parent
	}
	name := parts.last()
	file := win_open_relative(parent, name, false)!
	defer { C.CloseHandle(file) }
	meta := win_stat(file, false, full + '\\' + name)!
	if meta.nNumberOfLinks != 1 || meta.nFileSizeHigh != 0 || meta.nFileSizeLow == 0
		|| meta.nFileSizeLow > u32(limit) {
		return error('ローカル素材は上限内の単一リンクの通常ファイルである必要があります。')
	}
	mut data := []u8{len: int(meta.nFileSizeLow)}
	mut count := u32(0)
	if !C.ReadFile(file, data.data, meta.nFileSizeLow, voidptr(&count), unsafe { nil })
		|| count != meta.nFileSizeLow {
		return error('ローカル素材を最後まで読み込めません。')
	}
	mut surplus := u8(0)
	if !C.ReadFile(file, &surplus, 1, voidptr(&count), unsafe { nil }) || count != 0 {
		return error('読み込み中にローカル素材のサイズが変わりました。')
	}
	return data
}
