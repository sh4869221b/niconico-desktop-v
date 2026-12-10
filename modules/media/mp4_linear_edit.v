module media

struct Mp4LinearEdit {
	leading     i64
	media_start i64
}

// FFmpeg's fragmented, open-ended form. Accept only a positive empty
// interval and a single continuous media interval at normal playback rate.
fn mp4_linear_edit(data []u8, container Box, movie_scale u32, track_scale u32) !Mp4LinearEdit {
	children := boxes(data, container.body, container.end)!
	if children.len != 1 {
		return error('unsupported MP4 linear edit container')
	}
	mut r := box_bytes(data, child(children, 'elst')!)
	if r.data.len != 32 || r.read_u32()! != 0 || r.read_u32()! != 2 {
		return error('unsupported MP4 linear edit list')
	}
	empty := r.read_u32()!
	if empty == 0 || r.read_u32()! != u32(0xffffffff) || r.read_u32()! != 0x10000
		|| r.read_u32()! != 0 {
		return error('unsupported MP4 linear edit entries')
	}
	start := i32(r.read_u32()!)
	if start < 0 || r.read_u32()! != 0x10000 {
		return error('unsupported MP4 linear edit media start or rate')
	}
	// Match the reference's nearest track tick without overflowing the product.
	numerator := u64(empty) * u64(track_scale)
	scale := u64(movie_scale)
	leading := numerator / scale + u64(numerator % scale * 2 >= scale)
	if leading == 0 || leading > u64(max_timestamp) {
		return error('MP4 linear edit exceeds timestamp bounds')
	}
	return Mp4LinearEdit{i64(leading), i64(start)}
}

fn (edit Mp4LinearEdit) place(mut samples []Sample) ! {
	offset := edit.leading - edit.media_start
	for i, sample in samples {
		if sample.pts < edit.media_start {
			return error('MP4 linear edit would discard a presented sample')
		}
		samples[i] = Sample{
			...sample
			dts: mp4_place_edit_tick(sample.dts, offset)!
			pts: mp4_place_edit_tick(sample.pts, offset)!
		}
	}
}

fn mp4_place_edit_tick(tick i64, offset i64) !i64 {
	if (offset > 0 && tick > max_timestamp - offset)
		|| (offset < 0 && tick < -max_timestamp - 1 - offset) {
		return error('MP4 linear edit exceeds timestamp bounds')
	}
	return tick + offset
}
