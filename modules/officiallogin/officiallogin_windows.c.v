module officiallogin

$if login_qa ? {
	#flag -DNICO_LOGIN_QA
}
#flag -DCOBJMACROS
#flag -I @VMODROOT/.toolchain/webview2/include
#flag -I @VMODROOT/modules/officiallogin/native
#flag -lole32
#flag -lshell32
#flag -luuid
#include "signin.h"

fn C.nico_signin(int, int, int, &int, &u8, int) int

pub fn run(offline_check bool, parent int) ! {
	execute(int(offline_check), parent, false, [])!
}

pub fn account_window(settings bool, portable bool) ! {
	execute(if settings { 3 } else { 0 }, 0, portable, [])!
}

// Read only the scoped cookie from the application's own WebView2 profile.
// The caller keeps this value in process memory and uses it on first-party HTTPS.
pub fn session_cookie(portable bool) !string {
	mut buffer := []u8{len: 4097}
	defer {
		for i in 0 .. buffer.len {
			buffer[i] = 0
		}
	}
	execute(2, 0, portable, buffer)!
	end := buffer.index(u8(0))
	if end <= 0 {
		return ''
	}
	return buffer[..end].bytestr()
}

fn execute(mode int, parent int, portable bool, buffer []u8) ! {
	mut step := 0
	hr := C.nico_signin(mode, parent, int(portable), &step, buffer.data, buffer.len)
	if hr < 0 {
		return error('公式ログインを利用できません [${step}] (0x${u32(hr):08x})')
	}
}

$if official_signin_probe ? {
	#flag -DNICO_LOGIN_PROFILE_PROBE

	pub fn check_profile(restart bool) ! {
		execute(if restart { 5 } else { 4 }, 0, false, [])!
	}
}
