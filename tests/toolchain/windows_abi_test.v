module main

import sokol.gfx

#flag -I @VMODROOT/tests/toolchain
#flag -I @VEXEROOT/thirdparty/sokol
#include "windows_abi.h"

fn C.nico_abi_range_size(&C.sg_range) uint
fn C.nico_abi_message(voidptr, u32, uint, C.ptrdiff_t) C.ptrdiff_t
fn C.nico_abi_dark_flag(voidptr, u32) i32

// The declarations use the same V types as the official UI compatibility patch.
// Exercise the SDK types without requiring a foreground desktop or audio device.
fn test_v3_ui_native_argument_width_and_sign() {
	assert sizeof(uint) == sizeof(voidptr)
	assert sizeof(int) == sizeof(voidptr)
	range := gfx.Range{
		size: uint(0x98765432abcdef01)
	}
	assert C.nico_abi_range_size(&range) == range.size
	assert C.nico_abi_message(unsafe { nil }, u32(0x8000), uint(0x98765432abcdef01),
		C.ptrdiff_t(-0x12345678abcdef01)) == C.ptrdiff_t(-0x23456789abcdef01)
	dark := i32(1)
	assert C.nico_abi_dark_flag(&dark, sizeof(dark)) == 1
}
