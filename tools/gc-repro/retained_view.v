module main

import os

struct Fragment {
	data []u8
}

fn views(copy_bytes bool) []Fragment {
	parent := []u8{len: 4096, init: 0x41}
	mut fragments := []Fragment{cap: 3}
	for offset in [700, 1800, 3000] {
		view := parent[offset..offset + 32]
		fragments << Fragment{
			data: if copy_bytes { view.clone() } else { view }
		}
	}
	return fragments
}

fn main() {
	if !gc_is_enabled() {
		eprintln('This reproduction requires an active collector.')
		exit(2)
	}
	copy_bytes := '--copy' in os.args
	mut retained := [][]Fragment{cap: 128}
	for _ in 0 .. 128 {
		retained << views(copy_bytes)
	}
	gc_collect()
	for group, fragments in retained {
		for row, fragment in fragments {
			for byte in fragment.data {
				if byte != 0x41 {
					eprintln('Changed byte in group ${group}, row ${row}: ${byte}')
					exit(1)
				}
			}
		}
	}
}
