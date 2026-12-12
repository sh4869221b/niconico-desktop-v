module main

import loginqa
import os

fn main() {
	result := launch() or {
		eprintln('Login QA: 専用の保存先を確認できません。起動を中止しました。')
		exit(1)
	}
	exit(result)
}

fn launch() !int {
	mut args := ['--gui-stream']
	$if login_qa_ci ? {
		if os.args.len > 1 {
			args = os.args[1..].clone()
			if args != ['--qa-write'] && args != ['--qa-read']
				&& !(args.len == 3 && args[0] == '--watch-ui-fixture' && args[2] == '--gui-stream') {
				return error('unexpected QA probe')
			}
		}
	} $else {
		if os.args.len != 1 { return error('no arguments expected') }
	}
	bundle := os.dir(os.executable())
	exe := os.join_path(bundle, 'NiconicoDesktopV-LoginQA.exe')
	if !os.is_file(exe) { return error('missing QA GUI') }
	mut env := loginqa.environment(true)!
	$if login_qa_ci ? {
		env['NICO_WATCH_UI_TRACE'] = os.join_path(env['LOCALAPPDATA'], 'catalog.trace')
		env['NICO_GUI_WATCH_TRACE'] = os.join_path(env['LOCALAPPDATA'], 'player.trace')
		if args[0] == '--watch-ui-fixture' && os.getenv('NICO_LOGIN_QA_SIGNED_FIXTURE') == '1' {
			env['NICO_CATALOG_TEST_ACCOUNT'] = '1'
			env['NICO_WATCH_SYNTHETIC_SESSION'] = '1'
		}
	}
	mut child := os.new_process(exe)
	child.set_work_folder(bundle)
	child.set_args(args)
	child.set_environment(env)
	child.run()
	defer { child.close() }
	child.wait()
	// Decode only the guard's bounded diagnostics. Preserve the launcher's
	// nonzero status for every refusal.
	if child.code >= 65536 && child.code < (2 << 24) {
		operation := (child.code >> 16) & 255
		web := child.code >> 24
		eprintln('Login QA [13] operation=${operation} web=${web} win32=${child.code & 65535}')
		return 1
	}
	if child.code != 0 {
		eprintln('Login QA: 起動または処理を中止しました [${child.code}]')
		return 1
	}
	return 0
}
