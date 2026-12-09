module officiallogin

#flag -DCOBJMACROS
#flag -I @VMODROOT/.toolchain/webview2/include
#flag -I @VMODROOT/modules/officiallogin/native
#flag -lole32
#flag -lshell32
#flag -luuid
#include "signin.h"

fn C.nico_signin(int, int, &int, &u8, int) int

pub fn run(offline_check bool, parent int) ! {
	execute(int(offline_check), parent, [])!
}

pub fn account_window(settings bool) ! {
	execute(if settings { 3 } else { 0 }, 0, [])!
}

// Read only the scoped cookie from the application's own WebView2 profile.
// The caller keeps this value in process memory and uses it on first-party HTTPS.
pub fn session_cookie() !string {
	mut buffer := []u8{len: 4097}
	defer {
		for i in 0 .. buffer.len {
			buffer[i] = 0
		}
	}
	execute(2, 0, buffer)!
	end := buffer.index(u8(0))
	if end <= 0 {
		return ''
	}
	return buffer[..end].bytestr()
}

fn execute(mode int, parent int, buffer []u8) ! {
	mut step := 0
	hr := C.nico_signin(mode, parent, &step, buffer.data, buffer.len)
	if hr < 0 {
		return error('公式ログインを利用できません [${step}] (0x${u32(hr):08x})')
	}
}
