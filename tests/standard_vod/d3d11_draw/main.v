module main

import gg

@[heap]
struct Pattern {
mut:
	graphics &gg.Context = unsafe { nil }
	image    int
}

fn (mut pattern Pattern) init() {
	pattern.image = pattern.graphics.new_streaming_image(2, 2, 4,
		min_filter: .nearest
		mag_filter: .nearest
	)
	pixels := [u8(255), 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255]
	pattern.graphics.update_pixel_data(pattern.image, pixels.data)
}

fn (mut pattern Pattern) frame() {
	graphics := pattern.graphics
	graphics.begin()
	graphics.draw_rect_filled(12, 16, 12, 12, gg.magenta)
	graphics.draw_image_by_id(32, 48, 128, 96, pattern.image)
	graphics.r.matrix_mode_texture()
	graphics.r.push_matrix()
	graphics.r.translate(1, 0, 0)
	graphics.r.scale(-1, 1, 1)
	graphics.r.matrix_mode_modelview()
	graphics.draw_image_by_id(180, 48, 128, 96, pattern.image)
	graphics.r.matrix_mode_texture()
	graphics.r.pop_matrix()
	graphics.r.matrix_mode_modelview()
	graphics.end()
}

fn main() {
	mut pattern := &Pattern{}
	pattern.graphics = gg.new_context(
		window_title: 'Niconico Desktop V D3D11 test pattern'
		width:        344
		height:       192
		bg_color:     gg.black
		user_data:    pattern
		init_fn:      pattern.init
		frame_fn:     pattern.frame
	)
	pattern.graphics.run()
}
