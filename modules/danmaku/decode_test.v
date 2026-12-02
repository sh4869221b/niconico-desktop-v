module danmaku

const synthetic_fixture = $embed_file('fixtures/synthetic.json').to_string()

fn test_decode_fixture_sorts_and_maps_commands() {
	timeline := decode_comments(synthetic_fixture)!
	assert timeline.len() == 4
	player := new_player(timeline)
	assert player.list_comment(0)?.text == '上に固定'
	assert player.list_comment(0)?.style == Style{ placement: .top, size: .big, rgb: 0xff0000 }
	assert player.list_comment(1)?.text == '同じ時刻の二番目'
	assert player.list_comment(1)?.style == Style{ rgb: 0x12abc0 }
	assert player.list_comment(2)?.style == Style{ placement: .bottom, size: .small, rgb: 0x0000ff }
	assert player.list_comment(3)?.text == '[括弧] と "引用"\n二行目 🙂'
	assert player.list_comment(3)?.user_key == ''
	assert player.list_comment(3)?.style == Style{}
}

fn test_command_precedence_and_unknown_tokens() {
	timeline := decode_comments('[{"position_ms":0,"text":"合成",
		"commands":["ue","shita","naka","red","#ff0","big","small","pulse","black"]},
		{"position_ms":0,"text":"合成","commands":null}]')!
	player := new_player(timeline)
	assert player.list_comment(0)?.style == Style{ size: .small, rgb: 0 }
	assert player.list_comment(1)?.style == Style{}
	for name, rgb in named_colors {
		parsed := parse_commands([name])!
		assert parsed.rgb == rgb
	}
}

fn test_invalid_records_fail_atomically_with_sanitized_errors() {
	for input in [
		'',
		'{}',
		'null',
		'[null]',
		'[[]]',
		'[{"text":"fixture-private"}]',
		'[{"position_ms":null,"text":"fixture-private"}]',
		'[{"position_ms":0}]',
		'[{"position_ms":0,"text":null}]',
		'[{"position_ms":"1","text":"fixture-private"}]',
		'[{"position_ms":1.0,"text":"fixture-private"}]',
		'[{"position_ms":1e1,"text":"fixture-private"}]',
		'[{"position_ms":9223372036854775808,"text":"fixture-private"}]',
		'[{"position_ms":-1,"text":"fixture-private"}]',
		'[{"position_ms":86400001,"text":"fixture-private"}]',
		'[{"position_ms":0,"text":"fixture-private","user_key":123}]',
		'[{"position_ms":0,"text":"fixture-private","user_key":"fixture slash/"}]',
		'[{"position_ms":0,"text":"fixture-private","commands":"ue"}]',
		'[{"position_ms":0,"text":"fixture-private","commands":[null]}]',
		'[{"position_ms":0,"text":"fixture-private","commands":["ue big"]}]',
		r'[{"position_ms":0,"text":"fixture-private\u0000"}]',
		r'[{"position_ms":0,"text":"fixture-private\u202e"}]',
		r'[{"position_ms":0,"text":"fixture-private\u0085"}]',
		r'[{"position_ms":0,"text":"fixture-private\uD800"}]',
		'[{"position_ms":0,"text":"fixture-good"},{"position_ms":0,"text":""}]',
		'[{"position_ms":0,"text":"fixture-private"},]',
		'[] []',
		'[{"position_ms":0,"text":"' + [u8(0xc0), 0x80].bytestr() + '"}]',
	] {
		if _ := decode_comments(input) {
			assert false, 'invalid synthetic input was accepted: ${input}'
		} else {
			assert err is ModelError && err.kind == .invalid_input
			assert !err.msg().contains('fixture')
		}
	}
}

fn test_schema_rejects_duplicate_unknown_and_escaped_keys() {
	for input in [
		'[{"position_ms":0,"position_ms":40,"text":"合成"}]',
		'[{"position_ms":0,"text":"合成","text":"別"}]',
		r'[{"position_ms":0,"user_key":"fixture-a","user_\u006bey":"fixture-b","text":"合成"}]',
		r'[{"position_ms":0,"te\u0078t":"合成"}]',
		'[{"position_ms":0,"text":"合成","unknown":true}]',
	] {
		if _ := decode_comments(input) {
			assert false, 'ambiguous or unsupported synthetic schema accepted'
		} else {
			assert err is ModelError && err.kind == .invalid_input
		}
	}
}

fn test_input_and_structural_limits() {
	entry := '{"position_ms":0,"text":"合成"}'
	rows_at_limit := '[' + (entry + ',').repeat(max_comments - 1) + entry + ']'
	assert decode_comments(rows_at_limit)!.len() == max_comments
	assert decode_comments(' '.repeat(max_input_bytes - 2) + '[]')!.len() == 0
	for input in [
		' '.repeat(max_input_bytes - 1) + '[]',
		'[' + (entry + ',').repeat(max_comments) + entry + ']',
		'[{"position_ms":0,"text":"合成","commands":[[]]}]',
		'[{"position_ms":0,"text":"' + 'あ'.repeat(171) + '"}]',
		'[{"position_ms":0,"text":"' + r'合成\n'.repeat(max_text_lines) + '合成"}]',
		'[{"position_ms":0,"text":"合成","commands":[' + '"naka",'.repeat(max_commands) + '"ue"]}]',
		'[{"position_ms":0,"text":"合成","commands":["' + 'x'.repeat(max_command_bytes + 1) + '"]}]',
	] {
		if _ := decode_comments(input) {
			assert false, 'oversized synthetic input was accepted'
		} else {
			assert err is ModelError && err.kind == .limit_exceeded
		}
	}
}

fn test_surrogate_pair_is_plain_text_and_quoted_delimiters_are_data() {
	body := r'[{"position_ms":0,"text":"[\"]{{},,,,,,,,,,,,,,,,,,,,,,,,, \uD83D\uDE42","user_key":null}]'
	player := new_player(decode_comments(body)!)
	assert player.list_comment(0)?.text.ends_with('🙂')
	assert player.list_comment(0)?.user_key == ''
}
