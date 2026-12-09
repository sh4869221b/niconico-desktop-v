module localvod

import os
import rand

fn test_source_is_pinned_and_rejects_nonregular_or_oversize_entries() ! {
	base := os.join_path(os.temp_dir(), 'nico-local-' + rand.uuid_v4())
	defer { os.rmdir_all(base) or {} }
	root := os.join_path(base, 'root')
	nested := os.join_path(root, 'nested')
	os.mkdir_all(nested)!
	os.write_file(os.join_path(root, 'master.m3u8'), 'original')!
	os.write_file(os.join_path(nested, 'fragment.m4s'), 'bounded')!
	os.write_file(os.join_path(base, 'outside.m4s'), 'outside')!
	os.symlink(os.join_path(base, 'outside.m4s'), os.join_path(root, 'link.m4s'))!
	os.symlink(nested, os.join_path(root, 'linked'))!
	os.symlink(root, os.join_path(base, 'linked-root'))!
	os.link(os.join_path(base, 'outside.m4s'), os.join_path(root, 'hard.m4s'))!
	os.mkdir(os.join_path(root, 'directory.m4s'))!

	if _ := open(os.join_path(base, 'linked-root', 'master.m3u8')) {
		assert false, 'root symlink'
	}
	mut src := open(os.join_path(root, 'master.m3u8'))!
	defer { src.close() }
	assert src.read('nested/fragment.m4s', '.m4s', 7)!.bytestr() == 'bounded'
	for path in ['link.m4s', 'linked/fragment.m4s', 'hard.m4s', 'directory.m4s', '../outside.m4s',
		'does-not-exist.m4s'] {
		if _ := src.read(path, '.m4s', 16) {
			assert false, path
		}
	}
	if _ := src.read('nested/fragment.m4s', '.m4s', 6) {
		assert false, 'oversize data'
	}

	os.mv(root, os.join_path(base, 'saved'))!
	os.mkdir(root)!
	os.write_file(os.join_path(root, 'master.m3u8'), 'replacement')!
	assert src.read(src.master, '.m3u8', 16)!.bytestr() == 'original'
	src.close()
	mut replacement := open(os.join_path(root, 'master.m3u8'))!
	defer { replacement.close() }
	src.close()
	if _ := src.read(src.master, '.m3u8', 16) {
		assert false, 'closed source'
	}
	assert replacement.read(replacement.master, '.m3u8', 16)!.bytestr() == 'replacement'
}
