module localvod

// Keep Windows filenames unambiguous across the DOS and NT namespaces.
// Only the selected absolute path may contain interior ASCII spaces.
fn windows_part(name string) ! {
	if name.len == 0 || name.len > 255 || name[0] in [`.`, ` `] || name[name.len - 1] in [`.`, ` `] {
		return error(path_error)
	}
	for c in name {
		if !(c < 0x80 && c.is_alnum()) && c !in [`-`, `_`, `.`, ` `] {
			return error(path_error)
		}
	}
	base := name.all_before('.').trim_right(' ').to_upper()
	if base in ['CON', 'PRN', 'AUX', 'NUL']
		|| (base.len == 4 && (base.starts_with('COM') || base.starts_with('LPT')) && base[3] >= `0`
		&& base[3] <= `9`) {
		return error(path_error)
	}
}

fn windows_master_path(path string) !(string, []string, string) {
	return windows_media_path(path, '.m3u8')
}

fn windows_media_path(path string, extension string) !(string, []string, string) {
	if path.len < 4 || path.len > 4095 || !path[0].is_letter() || path[0] >= 0x80
		|| path[1..3] != ':\\' {
		return error('Windows のドライブ文字から始まる絶対 ${extension} パスを指定してください。')
	}
	parts := path[3..].split('\\')
	if parts.len > 64 {
		return error(path_error)
	}
	for part in parts {
		windows_part(part)!
	}
	master := resolve('', parts.last(), extension)!
	return path[..2].to_upper(), parts[..parts.len - 1], master
}

// QueryDosDeviceW may return a redirector, mapped drive, or SUBST path.
// Admit only the exact kernel volume object name. Do not open a DOS path
// afterward: it could resolve through a changed drive-letter mapping.
fn windows_volume_name(mapping string) !string {
	prefix := '\\Device\\HarddiskVolume'
	if !mapping.starts_with(prefix) || mapping.len == prefix.len || mapping.len > prefix.len + 10 {
		return error('Windows ローカル再生は直接割り当てられたローカル NTFS ボリュームに限定されます。')
	}
	for c in mapping[prefix.len..] {
		if c < `0` || c > `9` {
			return error(path_error)
		}
	}
	return mapping
}
