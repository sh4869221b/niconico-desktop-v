module main

import json2
import media
import os

struct Rejection {
	decoded_prefix         int
	first_rejected_picture int
	error                  string
}

// Read the initialization and fragment from the exact synthetic HLS
// rendition consumed by the baseline app, one coded picture at a time.
fn inspect(init_path string, fragment_path string) !Rejection {
	init := media.parse_init(os.read_bytes(init_path)!)!
	samples := media.demux_fragment(init, os.read_bytes(fragment_path)!)!
	if samples.len != 16 || init.tracks.len != 1 {
		return error('unexpected synthetic P-slot probe layout')
	}
	mut decoder := media.new_avc_decoder_with_options(init.tracks[0], media.AvcDecoderOptions{
		allow_x264_cabac_padding_bit: true
	})!
	for index, sample in samples {
		decoder.decode(sample) or {
			return Rejection{
				decoded_prefix:         index
				first_rejected_picture: index + 1
				error:                  err.msg()
			}
		}
	}
	return error('the sequential decoder accepted all 16 pictures')
}

fn main() {
	if os.args.len != 3 {
		exit(1)
	}
	result := inspect(os.args[1], os.args[2]) or {
		eprintln(err.msg())
		exit(1)
	}
	println(json2.encode(result))
}
