module danmaku

import encoding.utf8
import x.json2
import strconv

// V 0.5.2's x.json2 generic decoder requires a public target type.
pub struct WireComment {
	position_ms string @[raw]
	user_key    ?string
	text        string
	commands    ?[]string
}

struct OrderedComment {
	comment Comment
	order   int
}

fn field_bit(key string) u8 {
	return match key {
		'position_ms' { 1 }
		'user_key' { 2 }
		'text' { 4 }
		'commands' { 8 }
		else { 0 }
	}
}

// Check structural limits before allocating the decoded containers. The JSON
// decoder checks the full grammar, including string escapes and scalar types.
fn preflight(input string) ! {
	if input.len > max_input_bytes {
		return ModelError{ kind: .limit_exceeded }
	}
	if !input.trim_space().starts_with('[') || !utf8.validate_str(input) {
		return ModelError{ kind: .invalid_input }
	}

	limits := [max_comments, 4, max_commands]!
	mut slots := [3]int{}
	mut depth := 0
	mut quoted := false
	mut escaped := false
	mut expect_key := false
	mut key_start := -1
	mut seen_fields := u8(0)
	for i, b in input {
		if quoted {
			if escaped {
				escaped = false
			} else if b == `\\` {
				escaped = true
			} else if b == `"` {
				quoted = false
				if key_start >= 0 {
					bit := field_bit(input[key_start..i])
					if bit == 0 || (seen_fields & bit) != 0 {
						return ModelError{ kind: .invalid_input }
					}
					seen_fields |= bit
					key_start = -1
				}
			}
			continue
		}
		match b {
			`"` {
				quoted = true
				if depth == 2 && expect_key {
					key_start = i + 1
					expect_key = false
				}
			}
			`[`, `{` {
				if depth == limits.len {
					return ModelError{ kind: .limit_exceeded }
				}
				if depth == 1 && b == `{` {
					expect_key = true
					seen_fields = 0
				}
				slots[depth] = 1
				depth++
			}
			`]`, `}` {
				if depth == 0 {
					return ModelError{ kind: .invalid_input }
				}
				depth--
			}
			`,` {
				if depth == 0 {
					return ModelError{ kind: .invalid_input }
				}
				slots[depth - 1]++
				if slots[depth - 1] > limits[depth - 1] {
					return ModelError{ kind: .limit_exceeded }
				}
				if depth == 2 {
					expect_key = true
				}
			}
			else {}
		}
	}
	if depth != 0 || quoted {
		return ModelError{ kind: .invalid_input }
	}
}

fn valid_user_key(key string) bool {
	if key.len > max_user_key_bytes {
		return false
	}
	for b in key {
		if !b.is_alnum() && b !in [`_`, `-`, `.`, `:`] {
			return false
		}
	}
	return true
}

// The service adapter can reject one unsuitable body without invalidating
// unrelated rows. Local JSON still goes through the atomic decoder below.
pub fn displayable_text(text string) bool {
	validate_text(text) or { return false }
	return true
}

fn validate_text(text string) ! {
	if text.len > max_text_bytes || text.count('\n') >= max_text_lines {
		return ModelError{ kind: .limit_exceeded }
	}
	if text.len == 0 || !utf8.validate_str(text) {
		return ModelError{ kind: .invalid_input }
	}
	for ch in text.runes() {
		if ch == `\n` {
			continue
		}
		if ch < 0x20 || (ch >= 0x7f && ch <= 0x9f) || ch in [rune(0x61c), 0x200e, 0x200f, 0x2028,
			0x2029] || (ch >= 0x202a && ch <= 0x202e) || (ch >= 0x2066 && ch <= 0x2069) {
			return ModelError{ kind: .invalid_input }
		}
	}
}

fn (wire WireComment) comment() !Comment {
	// The standard decoder may coerce a JSON decimal into an integer.
	// Positions use digits-only JSON tokens so a seek never rounds a timestamp.
	if wire.position_ms == '' {
		return ModelError{ kind: .invalid_input }
	}
	for b in wire.position_ms {
		if b < `0` || b > `9` {
			return ModelError{ kind: .invalid_input }
		}
	}
	position := strconv.parse_int(wire.position_ms, 10, 64) or {
		return ModelError{ kind: .invalid_input }
	}
	key := wire.user_key or { '' }
	if position > max_position_ms || !valid_user_key(key) {
		return ModelError{ kind: .invalid_input }
	}
	validate_text(wire.text)!
	return Comment{
		position_ms: position
		user_key:    key
		text:        wire.text
		style:       parse_commands(wire.commands or { []string{} })!
	}
}

// decode_comments decodes the module's local JSON format atomically.
pub fn decode_comments(input string) !Timeline {
	preflight(input)!
	rows := json2.decode[[]WireComment](input, strict: true) or {
		return ModelError{ kind: .invalid_input }
	}
	mut ordered := []OrderedComment{cap: rows.len}
	for i, row in rows {
		ordered << OrderedComment{ comment: row.comment()!, order: i }
	}
	ordered.sort_with_compare(fn (a &OrderedComment, b &OrderedComment) int {
		if a.comment.position_ms != b.comment.position_ms {
			return if a.comment.position_ms < b.comment.position_ms { -1 } else { 1 }
		}
		return a.order - b.order
	})
	return Timeline{ rows: ordered.map(it.comment) }
}
