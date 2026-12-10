module playback

#flag windows -ldxgi
#flag windows -I @VMODROOT/modules/playback/native
#include "ffmpeg_dxgi.h"

fn C.nico_ffmpeg_dxgi(&u32, &u32, int) int

// Return explicit, unambiguous candidates. No adapter is selected by default.
pub fn ffmpeg_dxgi_choices() ![]string {
	mut pci := [32]u32{}
	mut flags := [32]u32{}
	count := C.nico_ffmpeg_dxgi(&pci[0], &flags[0], pci.len)
	if count < 0 || count > pci.len {
		return error('DXGI アダプターの一覧を取得できません。')
	}
	return ffmpeg_gpu_choices(pci[..count], flags[..count])
}
