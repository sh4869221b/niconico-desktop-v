module visitor

import os

pub const prefix = 'NicoV-Visitor-'

const profile_keys = ['APPDATA', 'HOME', 'LOCALAPPDATA', 'TEMP', 'TMP', 'TMPDIR', 'USERPROFILE',
	'XDG_CACHE_HOME', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME']

// Build a new environment, never copy the caller's. This has to happen before
// loading vlang/gui: gui.font_file_icon is initialized before main().
pub fn environment(root string, bundle string, windows string) map[string]string {
	mut env := {
		'FONTCONFIG_FILE': os.join_path(bundle, 'fonts.conf')
		'FONTCONFIG_PATH': bundle
		'PATH':            os.join_path(windows, 'System32')
		'SystemRoot':      windows
		'WINDIR':          windows
	}
	for key in profile_keys {
		env[key] = root
	}
	return env
}

fn profile_name_valid(name string) bool {
	if name.len != prefix.len + 32 || !name.starts_with(prefix) {
		return false
	}
	for c in name[prefix.len..] {
		if !c.is_digit() && (c < `a` || c > `f`) {
			return false
		}
	}
	return true
}

// Both processes must fail closed on a missing/partial environment. No library
// or WebView profile is opened even with a valid visitor environment.
pub fn check_environment() ! {
	root := os.getenv('LOCALAPPDATA')
	if !os.is_abs_path(root) || !profile_name_valid(os.base(root)) || !os.is_dir(root)
		|| os.is_link(root) {
		return error('invalid visitor directory')
	}
	bundle := os.dir(os.executable())
	for key, value in environment(root, bundle, os.getenv('SystemRoot')) {
		if value == '' || os.getenv(key) != value {
			return error('missing visitor environment')
		}
	}
	if !os.is_file(os.join_path(bundle, 'fonts.conf')) {
		return error('missing visitor fonts.conf')
	}
}

pub fn accepts(args []string) bool {
	if args == ['--gui-stream', '--visitor'] {
		return true
	}
	if args.len == 3 && args[0] == '--gui-watch-child' {
		// The existing child entry separately requires two distinct pipe handles.
		return true
	}
	$if watch_ui_probe ? {
		return args.len == 4 && args[0] == '--watch-ui-fixture'
			&& args[2..] == ['--gui-stream', '--visitor']
	}
	return false
}
