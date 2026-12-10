module main

import gui
import math
import niconico
import stbi

const catalog_art_width = 320
const catalog_art_height = 180

struct CatalogArtReply {
	url    string
	pixels []u8
}

struct CatalogArt {
mut:
	want     string
	inflight bool
	loaded   bool
	texture  int
	reply    chan CatalogArtReply = chan CatalogArtReply{cap: 1}
}

fn (mut art CatalogArt) update_selection(url string, client niconico.Client) {
	if art.want == url { return }
	art.want = url
	art.loaded = false
	if !art.inflight && url != '' {
		art.request(client)
	}
}

fn (mut art CatalogArt) request(client niconico.Client) {
	art.inflight = true
	spawn fetch_catalog_art(client, art.want, art.reply)
}

fn (mut art CatalogArt) poll(client niconico.Client, mut window gui.Window) bool {
	if !art.inflight { return false }
	select {
		result := <-art.reply {
			art.inflight = false
			if result.url != art.want {
				if art.want != '' { art.request(client) }
				return false
			}
			art.loaded = result.pixels.len == catalog_art_width * catalog_art_height * 4
			if art.loaded {
				mut context := window.context()
				context.update_pixel_data(art.texture, result.pixels.data)
			}
			return true
		}
		else {
		}
	}
	return false
}

fn fetch_catalog_art(client niconico.Client, url string, reply chan CatalogArtReply) {
	pixels := catalog_art_pixels(client, url) or { []u8{} }
	reply <- CatalogArtReply{ url: url, pixels: pixels }
}

fn catalog_art_pixels(client niconico.Client, url string) ![]u8 {
	bytes := client.fetch_thumbnail(url)!
	info := stbi.info_from_memory(bytes.data, bytes.len)!
	if info.width < 1 || info.height < 1 || info.width > 1024 || info.height > 1024 {
		return error('thumbnail dimensions out of bounds')
	}
	mut image := stbi.load_from_memory(bytes.data, bytes.len)!
	defer { image.free() }
	wide := image.width * catalog_art_height > image.height * catalog_art_width
	width := if wide {
		catalog_art_width
	} else {
		math.max(1, image.width * catalog_art_height / image.height)
	}
	height := if wide {
		math.max(1, image.height * catalog_art_width / image.width)
	} else {
		catalog_art_height
	}
	mut scaled := stbi.resize_uint8(&image, width, height)!
	defer { scaled.free() }
	mut pixels := []u8{len: catalog_art_width * catalog_art_height * 4}
	for i in 0 .. catalog_art_width * catalog_art_height {
		pixels[4 * i + 3] = 255
	}
	offset_x, offset_y := (catalog_art_width - width) / 2, (catalog_art_height - height) / 2
	for row in 0 .. height {
		start := (offset_x + (row + offset_y) * catalog_art_width) * 4
		unsafe { vmemcpy(&u8(pixels.data) + start, scaled.data + row * width * 4, width * 4) }
	}
	return pixels
}
