module main

import gui
import app
import math
import niconico
import stbi

const catalog_art_width = 320
const catalog_art_height = 180
const catalog_tile_width = 112
const catalog_tile_height = 63

// One small texture per result slot and one request in flight for the visible page.
struct CatalogTiles {
mut:
	textures []int
	slots    map[string]int
	done     map[string]bool
	pending  string
	reply    chan CatalogArtReply = chan CatalogArtReply{cap: 1}
}

fn (mut tiles CatalogTiles) set_page(videos []app.Video) {
	tiles.slots.clear()
	tiles.done.clear()
	for video in videos {
		if video.thumbnail_url != '' && video.thumbnail_url !in tiles.slots
			&& tiles.slots.len < tiles.textures.len {
			tiles.slots[video.thumbnail_url] = tiles.slots.len
		}
	}
}

fn (tiles &CatalogTiles) texture(url string) ?int {
	if tiles.done[url] {
		return tiles.textures[tiles.slots[url]]
	}
	return none
}

fn (mut tiles CatalogTiles) update(videos []app.Video, client niconico.Client, mut w gui.Window) bool {
	mut changed := false
	if tiles.pending != '' {
		select {
			result := <-tiles.reply {
				tiles.pending = ''
				if slot := tiles.slots[result.url] {
					ready := result.pixels.len == catalog_tile_width * catalog_tile_height * 4
					tiles.done[result.url] = ready
					if ready {
						mut context := w.context()
						context.update_pixel_data(tiles.textures[slot], result.pixels.data)
						changed = true
					}
				}
			}
			else {
				return false
			}
		}
	}
	viewport := w.find_layout_by_id('catalog-results') or { return changed }
	for video in videos {
		url := video.thumbnail_url
		if url !in tiles.slots || url in tiles.done { continue }
		layout := w.find_layout_by_id('catalog-tile-' + video.id) or { continue }
		if layout.shape.y + layout.shape.height > viewport.shape.y
			&& layout.shape.y < viewport.shape.y + viewport.shape.height {
			tiles.pending = url
			spawn fetch_catalog_art(client, url, catalog_tile_width, catalog_tile_height, tiles.reply)
			break
		}
	}
	return changed
}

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
	spawn fetch_catalog_art(client, art.want, catalog_art_width, catalog_art_height, art.reply)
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

fn fetch_catalog_art(client niconico.Client, url string, width int, height int, reply chan CatalogArtReply) {
	pixels := catalog_art_pixels(client, url, width, height) or { []u8{} }
	reply <- CatalogArtReply{ url: url, pixels: pixels }
}

fn catalog_art_pixels(client niconico.Client, url string, target_width int, target_height int) ![]u8 {
	bytes := client.fetch_thumbnail(url)!
	info := stbi.info_from_memory(bytes.data, bytes.len)!
	if info.width < 1 || info.height < 1 || info.width > 1024 || info.height > 1024 {
		return error('thumbnail dimensions out of bounds')
	}
	mut image := stbi.load_from_memory(bytes.data, bytes.len)!
	defer { image.free() }
	wide := image.width * target_height > image.height * target_width
	width := if wide {
		target_width
	} else {
		math.max(1, image.width * target_height / image.height)
	}
	height := if wide {
		math.max(1, image.height * target_width / image.width)
	} else {
		target_height
	}
	mut scaled := stbi.resize_uint8(&image, width, height)!
	defer { scaled.free() }
	mut pixels := []u8{len: target_width * target_height * 4}
	for i in 0 .. target_width * target_height {
		pixels[4 * i + 3] = 255
	}
	offset_x, offset_y := (target_width - width) / 2, (target_height - height) / 2
	for row in 0 .. height {
		start := (offset_x + (row + offset_y) * target_width) * 4
		unsafe { vmemcpy(&u8(pixels.data) + start, scaled.data + row * width * 4, width * 4) }
	}
	return pixels
}
