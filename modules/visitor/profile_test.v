module visitor

fn test_guest_invocation_and_profile_are_narrow() {
	assert accepts(['--gui-stream', '--visitor'])
	assert accepts(['--gui-watch-child', '11', '12'])
	for args in [[]string{}, ['--gui-stream'], ['--visitor'], ['--portable'], ['--official-login'],
		['--gui-stream', '--visitor', '--portable'], ['--local-video', '--visitor'],
		['--gui-stream', '--visitor', '--fixture'], ['--gui-stream', '--visitor', '--official-login']] {
		assert !accepts(args)
	}
	name := prefix + '0123456789abcdef'.repeat(2)
	assert profile_name_valid(name)
	for invalid in ['', 'NiconicoDesktopV', 'NiconicoDesktopV-WebView2', name + '.',
		name[..name.len - 1], prefix + 'z'.repeat(32), prefix + '..' + '0'.repeat(30)] {
		assert !profile_name_valid(invalid)
	}
}

fn test_visitor_environment_has_no_inherited_overrides() {
	env := environment('guest', 'bundle', 'system')
	for key in profile_keys {
		assert env[key] == 'guest'
	}
	for key in ['NICONICO_FIXTURE_LIBRARY_DIR', 'NICONICO_UI_FONT', 'NICO_CATALOG_TEST_ACCOUNT',
		'NICO_WATCH_SYNTHETIC_SESSION', 'SSL_CERT_FILE', 'HTTPS_PROXY', 'WEBVIEW2_USER_DATA_FOLDER'] {
		assert key !in env
	}
}
