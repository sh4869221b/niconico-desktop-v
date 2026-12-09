module main

import media

@[direct_array_access; inline]
fn stream_store_rgb(luma u8, red int, green int, blue int, mut pixels []u8, offset int) {
	gray := 298 * (int(luma) - 16)
	pixels[offset] = byte_color((gray + red) >> 8)
	pixels[offset + 1] = byte_color((gray + green) >> 8)
	pixels[offset + 2] = byte_color((gray + blue) >> 8)
}

// Each chroma sample contributes to four luma samples. Preserve the BT.601
// integer numerator and clamping, and leave the caller's opaque alpha intact.
@[direct_array_access]
fn fill_stream_rgba(frame media.VideoFrame, mut pixels []u8) {
	plane := stream_width * stream_height
	if frame.width != stream_width || frame.height != stream_height || frame.y.len != plane
		|| frame.cb.len != plane / 4 || frame.cr.len != plane / 4 || pixels.len != plane * 4 {
		fill_demo_rgba(frame, mut pixels)
		return
	}
	for y in 0 .. stream_height / 2 {
		top := y * stream_width * 2
		for x in 0 .. stream_width / 2 {
			chroma := y * (stream_width / 2) + x
			cb := int(frame.cb[chroma]) - 128
			cr := int(frame.cr[chroma]) - 128
			red := 409 * cr + 128
			green := -100 * cb - 208 * cr + 128
			blue := 516 * cb + 128
			luma := top + x * 2
			below := luma + stream_width
			stream_store_rgb(frame.y[luma], red, green, blue, mut pixels, 4 * luma)
			stream_store_rgb(frame.y[luma + 1], red, green, blue, mut pixels, 4 * (luma + 1))
			stream_store_rgb(frame.y[below], red, green, blue, mut pixels, 4 * below)
			stream_store_rgb(frame.y[below + 1], red, green, blue, mut pixels, 4 * (below + 1))
		}
	}
}
