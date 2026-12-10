module main

import encoding.binary
import media
import os

const max_indexed_file = 32 * 1024 * 1024

struct IndexedRequest {
	generation u64
	fragment   int
}

fn (mut file IndexedFile) index(track media.Track) ! {
	mut offset := 0
	mut box_number := 0
	for offset < file.extent() {
		header := file.read_at(offset, 8, 8)!
		size := binary.big_endian_u32(header)
		if size < 8 || size > u32(file.extent() - offset) {
			return error('indexed MP4 box exceeds file extent')
		}
		kind := header[4..8].bytestr()
		expected := ['styp', 'sidx', 'moof', 'mdat'][box_number]
		if kind != expected {
			return error('unsupported indexed MP4 box layout')
		}
		if kind == 'moof' {
			file.moof_base = offset
			file.moof_bytes = int(size)
		}
		if kind == 'mdat' {
			if offset + int(size) != file.extent() {
				return error('indexed MP4 expects one final mdat')
			}
			moof := file.read_at(file.moof_base, file.moof_bytes, media.diagnostic_moof_limit)!
			file.spans = media.diagnostic_video_index(track, moof, offset + 8 - file.moof_base,
				offset + int(size) - file.moof_base, file.request.fragment == 0)!
			file.verify()!
			return
		}
		offset += int(size)
		box_number++
	}
	return error('indexed MP4 has no final mdat')
}

fn (mut f IndexedFile) read_au(current IndexedRequest, index int) !media.Sample {
	if current != f.request || index != f.next || index >= f.spans.len {
		return error('stale indexed fragment or sample request')
	}
	span := f.spans[index]
	bytes := f.read_at(f.moof_base + span.offset, span.size, max_segment_bytes)!
	f.next++
	return media.Sample{ ...span.sample, data: bytes }
}

fn indexed_sample_path(root string, name string) !string {
	check(name.len > 4 && name.len < 64 && name.ends_with('.m4s'),
		'unsupported indexed fixture resource name')!
	for ch in name[..name.len - 4] {
		check(ch.is_alnum() || ch == `-` || ch == `_`, 'unsupported indexed fixture resource name')!
	}
	return os.join_path(root, name)
}
