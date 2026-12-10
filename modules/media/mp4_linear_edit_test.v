module media

import encoding.binary
import encoding.hex

fn test_mp4_linear_edit_rescales_and_places_signed_timestamps() ! {
	data := hex.decode('00000028656c7374000000000000000200000042ffffffff00010000000000000000040000010000')!
	edit := mp4_linear_edit(data, Box{ end: data.len }, 1000, 15360)!
	assert edit.leading == 1014 && edit.media_start == 1024
	mut samples := [Sample{ dts: 0, pts: 1024, duration: 512 }]
	edit.place(mut samples)!
	assert samples[0].dts == -10 && samples[0].pts == 1014 && samples[0].duration == 512
	mut early := [Sample{ dts: 0, pts: 1023, duration: 512 }]
	if _ := edit.place(mut early) {
		assert false, 'linear edit would discard a presented sample'
	}
}

fn test_mp4_linear_edit_rejects_unsupported_shape_and_timestamp_overflow() ! {
	empty := hex.decode('00000028656c7374000000000000000200000042ffffffff00010000000000000000040000010000')!
	for offset, value in {
		8:  u32(0x01000000) // Unqualified version.
		12: u32(3) // Additional edit.
		16: u32(0) // Missing positive leading interval.
		20: u32(0) // First edit is not empty.
		24: u32(0) // Dwell.
		28: u32(60) // Finite second edit.
		32: u32(0xffffffff) // Missing nonempty media interval.
		36: u32(0x20000) // Non-unit playback rate.
	} {
		mut data := empty.clone()
		binary.big_endian_put_u32(mut data[offset..], value)
		if _ := mp4_linear_edit(data, Box{ end: data.len }, 1000, 15360) {
			assert false, 'accepted an unsupported linear edit field at byte ${offset}'
		}
	}
	mut overflow := empty.clone()
	binary.big_endian_put_u32(mut overflow[16..], u32(0xffffffff))
	if _ := mp4_linear_edit(overflow, Box{ end: overflow.len }, 1, u32(0xffffffff)) {
		assert false, 'track timestamp overflows'
	}
	if _ := mp4_place_edit_tick(max_timestamp, 1) {
		assert false, 'positive shift overflows'
	}
	if _ := mp4_place_edit_tick(-max_timestamp - 1, -1) {
		assert false, 'negative shift underflows'
	}
}
