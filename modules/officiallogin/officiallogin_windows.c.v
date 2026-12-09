module officiallogin

#flag -DCOBJMACROS
#flag -I @VMODROOT/.toolchain/webview2/include
#flag -I @VMODROOT/modules/officiallogin/native
#flag -lole32
#flag -lshell32
#flag -luuid
#include "signin.h"

fn C.nico_signin(int, int, &int) int

pub fn run(offline_check bool, parent int) ! {
	mut step := 0
	hr := C.nico_signin(int(offline_check), parent, &step)
	if hr < 0 {
		return error('公式ログインを利用できません [${step}] (0x${u32(hr):08x})')
	}
}
