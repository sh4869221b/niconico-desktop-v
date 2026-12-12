// This launcher deliberately has no GUI, network, library or login imports.
module main

import crypto.rand
import os
import visitor

#flag -lshell32
#include <windows.h>
#include <shlobj.h>

fn C.SHGetFolderPathW(voidptr, int, voidptr, u32, &u16) int
fn C.GetWindowsDirectoryW(&u16, u32) u32

fn main() {
	code := launch() or {
		eprintln('ゲスト検証を開始できません。展開先とローカルの保存先を確認してください。')
		exit(1)
	}
	exit(code)
}

fn launch() !int {
	mut args := os.args[1..].clone()
	$if watch_ui_probe ? {
		if args.len != 4 || args[0] != '--watch-ui-fixture' {
			return error('loopback probe only')
		}
	}
	if args.len == 0 {
		args = ['--gui-stream', '--visitor']
	}
	if !visitor.accepts(args) || args[0] == '--gui-watch-child' {
		return error('invalid visitor options')
	}
	mut win := [260]u16{}
	mut local := [260]u16{}
	length := C.GetWindowsDirectoryW(&win[0], 260)
	if length == 0 || length >= 260
		|| C.SHGetFolderPathW(unsafe { nil }, C.CSIDL_LOCAL_APPDATA, unsafe { nil }, 0, &local[0]) != 0 {
		return error('no local Windows directory')
	}
	windows := unsafe { string_from_wide(&win[0]) }
	parent := unsafe { string_from_wide(&local[0]) }
	if parent.len < 3 || !parent[0].is_letter() || parent[1..3] != ':\\' {
		return error('local drive required')
	}
	root := os.join_path(parent, visitor.prefix + rand.bytes(16)!.hex())
	bundle := os.dir(os.executable())
	exe := os.join_path(bundle, 'NiconicoDesktopV-Visitor.exe')
	if !os.is_file(exe) || !os.is_file(os.join_path(bundle, 'fonts.conf')) {
		return error('incomplete visitor kit')
	}
	// Exclusive CreateDirectoryW. Never open an existing profile or recursively
	// delete a directory supplied by the caller.
	os.mkdir(root)!
	mut env := visitor.environment(root, bundle, windows)
	$if watch_ui_probe ? {
		for key in ['NICO_WATCH_UI_TRACE', 'NICO_GUI_WATCH_TRACE'] {
			env[key] = os.getenv(key)
		}
	}
	mut child := os.new_process(exe)
	child.set_work_folder(bundle)
	child.set_args(args)
	child.set_environment(env)
	child.run()
	defer { child.close() }
	child.wait()
	return child.code
}
