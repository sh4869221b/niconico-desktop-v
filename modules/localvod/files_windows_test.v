module localvod

import os
import rand

#include <windows.h>

fn C.MoveFileExW(&u16, &u16, u32) bool

fn move_windows(from string, to string) bool {
	source := from.to_wide()
	target := to.to_wide()
	defer {
		unsafe {
			free(source)
			free(target)
		}
	}
	return C.MoveFileExW(source, target, 0)
}

fn test_windows_locks_selected_directory_until_source_closes() ! {
	scratch := os.getenv('NICO_LOCAL_VOD_WINDOWS_TEST')
	assert scratch != '', 'set NICO_LOCAL_VOD_WINDOWS_TEST to an unused local NTFS directory'
	base := os.join_path(scratch, 'local-vod-' + rand.uuid_v4())
	root := os.join_path(base, 'selected dir')
	relocated := os.join_path(base, 'moved')
	os.mkdir_all(root)!
	defer { os.rmdir_all(base) or {} }
	master := os.join_path(root, 'master.m3u8')
	os.write_file(master, 'original')!
	os.link(master, os.join_path(base, 'other.m3u8'))!
	mut src := open(master)!
	defer { src.close() }
	if _ := src.read(src.master, '.m3u8', 8) {
		assert false, 'hardlinked master'
	}
	os.rm(os.join_path(base, 'other.m3u8'))!
	assert src.read(src.master, '.m3u8', 8)!.bytestr() == 'original'
	if _ := src.read(src.master, '.m3u8', 7) {
		assert false, 'oversize master'
	}
	assert !move_windows(root, relocated)
	src.close()
	assert move_windows(root, relocated)
	src.close()
	if _ := src.read(src.master, '.m3u8', 8) {
		assert false, 'closed source'
	}
}
