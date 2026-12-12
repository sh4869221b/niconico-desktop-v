module danmaku

const named_colors = {
	'white':  u32(0xffffff)
	'red':    u32(0xff0000)
	'pink':   u32(0xff8080)
	'yellow': u32(0xffff00)
	'orange': u32(0xffcc00)
	'green':  u32(0x00ff00)
	'cyan':   u32(0x00ffff)
	'blue':   u32(0x0000ff)
	'purple': u32(0xc000ff)
	'black':  u32(0x000000)
}

fn hex_color(token string) ?u32 {
	if token.len != 7 || token[0] != `#` {
		return none
	}
	mut color := u32(0)
	for b in token[1..] {
		digit := match b {
			`0`...`9` { b - `0` }
			`a`...`f` { b - `a` + 10 }
			`A`...`F` { b - `A` + 10 }
			else { return none }
		}
		color = color * 16 + u32(digit)
	}
	return color
}

// Unknown printable instructions are harmless. Keep the same token grammar
// at the remote adapter and strict local decoder boundaries.
pub fn displayable_token(token string) bool {
	if token.len == 0 || token.len > max_command_bytes { return false }
	for b in token {
		if b < 0x21 || b > 0x7e { return false }
	}
	return true
}

fn parse_commands(commands []string) !Style {
	mut placement := Placement.scrolling
	mut size := Size.medium
	mut color := u32(0xffffff)
	for token in commands {
		if token.len > max_command_bytes {
			return ModelError{ kind: .limit_exceeded }
		}
		if !displayable_token(token) {
			return ModelError{ kind: .invalid_input }
		}
		match token {
			'naka' { placement = .scrolling }
			'ue' { placement = .top }
			'shita' { placement = .bottom }
			'small' { size = .small }
			'medium' { size = .medium }
			'big' { size = .big }
			else {
				if rgb := named_colors[token] {
					color = rgb
				} else if rgb := hex_color(token) {
					color = rgb
				}
			}
		}
	}
	return Style{ placement: placement, size: size, rgb: color }
}
