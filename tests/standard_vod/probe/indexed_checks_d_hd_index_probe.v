module main

import encoding.binary
import media
import os

// Use disposable copies of the generated file for reader boundary checks.
// No picture data is passed to AVC in these checks.
$if linux {
	fn indexed_file_checks(root string, work string) ! {
		master := read_playlist(root, 'master.m3u8')!
		selection := media.select_split_vod(master, 0, 'audio_1')!
		video := open_lane_for_mode(root, selection.video_uri, .avc, true)!
		track := video.track()!
		first := video.next_segment() or { return error('missing test fragment') }
		original := indexed_sample_path(root, first.uri)!
		check(!os.exists(work) && !os.is_link(work), 'test directory must be new')!
		os.mkdir(work, mode: 0o700)!
		request := IndexedRequest{ generation: 2, fragment: 0 }
		previous := IndexedRequest{ generation: 1, fragment: 0 }
		first_bad := os.join_path(work, 'truncated.m4s')
		size := os.file_size(original)
		check(size > 8 && size <= max_indexed_file, 'invalid boundary fixture')!
		mut bytes := os.read_bytes(original)!
		os.write_file_array(first_bad, bytes[..bytes.len - 1])!
		if bad := open_indexed_file(first_bad, request, track) {
			bad.close()
			return error('short fragment passed index validation')
		}

		// Point the first trun at its moof header rather than its mdat payload.
		trun := bytes.bytestr().index('trun') or { return error('missing test trun') }
		check(trun + 16 <= bytes.len && bytes[trun + 7] & 1 == 1, 'test trun lacks data offset')!
		binary.big_endian_put_u32(mut bytes[trun + 12..trun + 16], 0)
		bad_run := os.join_path(work, 'bad-run.m4s')
		os.write_file_array(bad_run, bytes)!
		if bad := open_indexed_file(bad_run, request, track) {
			bad.close()
			return error('out-of-mdat run passed index validation')
		}

		changed := os.join_path(work, 'changed.m4s')
		os.cp(original, changed)!
		mut file := open_indexed_file(changed, request, track)!
		defer { file.close() }
		if _ := file.read_au(previous, 0) {
			return error('old generation was accepted')
		}
		if _ := file.read_at(int(size) - 1, 2, 2) {
			return error('read past the file extent was accepted')
		}
		check(file.next == 0, 'rejected request advanced the sample index')!
		file.read_au(request, 0)!
		if _ := file.read_au(request, 0) {
			return error('old sample request was accepted')
		}
		check(file.next == 1, 'replay changed the sample index')!
		// Rewriting the same number of bytes on the same inode is a change.
		os.write_file_array(changed, bytes)!
		if _ := file.read_au(request, 1) {
			return error('same-size change after indexing was accepted')
		}
		check(file.next == 1, 'changed source advanced the sample index')!
		replaced := os.join_path(work, 'replaced.m4s')
		os.cp(original, replaced)!
		mut pinned := open_indexed_file(replaced, request, track)!
		defer { pinned.close() }
		os.mv(replaced, os.join_path(work, 'previous.m4s'))!
		os.cp(original, replaced)!
		if _ := pinned.read_au(request, 0) {
			return error('replacement of indexed path was accepted')
		}
		check(pinned.next == 0, 'replacement advanced the sample index')!
		println('indexed checks passed: truncated extent, bad run, read bounds, old generation, replay, same-size rewrite, replacement')
	}
}
