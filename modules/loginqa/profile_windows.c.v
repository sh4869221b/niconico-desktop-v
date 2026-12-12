module loginqa

import crypto.rand
import os
import visitor

#flag -D_WIN32_WINNT=0x0A00
#flag -ladvapi32
#flag -luserenv
#flag -lshell32
#flag -I @VMODROOT/modules/loginqa
#include "guard.h"

$if login_qa_ci ? {
	#flag -DNICO_LOGIN_QA_CI
}

fn C.nico_qa_root(&u16, bool) bool
fn C.nico_qa_catalog(&u16) int
fn C.nico_qa_player_scratch(&u16) bool
fn C.GetWindowsDirectoryW(&u16, u32) u32

pub fn environment(launcher bool) !map[string]string {
	for name in ['WEBVIEW2_USER_DATA_FOLDER', 'WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS',
		'WEBVIEW2_BROWSER_EXECUTABLE_FOLDER', 'WEBVIEW2_PIPE_FOR_SCRIPT_DEBUGGER',
		'WEBVIEW2_WAIT_FOR_SCRIPT_DEBUGGER'] {
		if os.getenv(name) != '' { return error('WebView2 override') }
	}
	mut local := [260]u16{}
	mut win := [260]u16{}
	length := C.GetWindowsDirectoryW(&win[0], win.len)
	if length == 0 || length >= win.len || !C.nico_qa_root(&local[0], launcher) {
		return error('QA storage unavailable')
	}
	root := unsafe { string_from_wide(&local[0]) }
	windows := unsafe { string_from_wide(&win[0]) }
	bundle := os.dir(os.executable())
	if !os.is_file(os.join_path(bundle, 'fonts.conf')) { return error('QA fonts missing') }
	if windows.len < 3 || windows[1..3] != ':\\' { return error('unsupported system drive') }
	mut env := visitor.environment(root, bundle, windows)
	// Resolve system caches as absolute paths, never relative to the kit.
	env['SystemDrive'] = windows[..2]
	return env
}

pub fn check(args []string) ! {
	mut ok := args == ['--gui-stream'] || (args.len == 3 && args[0] == '--gui-watch-child')
	$if login_qa_ci ? {
		ok = ok || args == ['--qa-write'] || args == ['--qa-read']
			|| (args.len == 3 && args[0] == '--watch-ui-fixture' && args[2] == '--gui-stream')
	}
	if !ok { return error('unsupported QA entry') }
	expected := environment(false)!
	for name, value in expected {
		if os.getenv(name) != value { return error('QA environment mismatch') }
	}
	if args[0] == '--gui-watch-child' {
		// Derive the parent only from the pinned local directory, never from
		// an argument. Leave LOCALAPPDATA in place for the QA library and NG.
		prefix := $if login_qa_ci ? { 'NicoV-QA-MF2-CI-' } $else { 'NicoV-QA-MF2-' }
		path := os.join_path(os.dir(expected['LOCALAPPDATA']), prefix + rand.bytes(16)!.hex())
		if !C.nico_qa_player_scratch(path.to_wide()) {
			return error('QA playback directory unavailable')
		}
	} else {
		failure := C.nico_qa_catalog(expected['LOCALAPPDATA'].to_wide())
		if failure != 0 {
			return error_with_code('QA profile is busy or unsafe', failure)
		}
	}
}
