module librarymodel

// windows_directory limits storage to a fully qualified drive path. The drive
// root is kept even if no directory components follow it.
fn windows_directory(path string) !string {
	value := path.replace('/', '\\')
	if value.len < 3 || !value[0].is_letter() || value[1..3] != ':\\' {
		return LibraryError{ kind: .invalid_input }
	}
	mut parts := []string{}
	for part in value[3..].split('\\') {
		if part == '' {
			continue
		}
		if part.ends_with('.') || part.ends_with(' ') || part.contains_any('<>:"|?*') {
			return LibraryError{ kind: .invalid_input }
		}
		device := part.all_before('.').trim_right(' ').to_upper()
		if device in ['CON', 'PRN', 'AUX', 'NUL', 'CONIN$', 'CONOUT$']
			|| ((device.starts_with('COM') || device.starts_with('LPT'))
				&& device[3..] in ['1', '2', '3', '4', '5', '6', '7', '8', '9', '¹', '²', '³']) {
			return LibraryError{ kind: .invalid_input }
		}
		for character in part {
			if character < 32 {
				return LibraryError{ kind: .invalid_input }
			}
		}
		parts << part
	}
	return value[..3] + parts.join('\\')
}
