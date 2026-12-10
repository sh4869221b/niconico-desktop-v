module playback

import os
import sync.stdatomic
import time

pub struct FFmpegTools {
	ffmpeg  string
	ffprobe string
}

@[heap]
struct FFmpegJob {
mut:
	cancelled u64
	done      chan FFmpegResult = chan FFmpegResult{cap: 1}
}

fn (mut job FFmpegJob) cancel() {
	stdatomic.store_u64(&job.cancelled, 1)
}

fn (job &FFmpegJob) check() ! {
	if stdatomic.load_u64(&job.cancelled) != 0 {
		return error('FFmpeg の要求を取り消しました。')
	}
}

// Match two binaries from the user's selected local install. Checking their
// reported versions also avoids mixing a PATH-resolved probe with this decoder.
pub fn installed_ffmpeg(path string) !FFmpegTools {
	return ffmpeg_tools(&FFmpegJob{}, path)
}

fn ffmpeg_tools(job &FFmpegJob, path string) !FFmpegTools {
	if !os.is_abs_path(path) {
		return error('ローカルにインストール済みの ffmpeg を選択してください。')
	}
	resolved := os.real_path(path)
	$if windows {
		if resolved.len < 4 || resolved[1] != `:` || path.len < 4 || path[1] != `:` {
			return error('ローカルドライブ上の ffmpeg.exe を選択してください。')
		}
	}
	ffmpeg_name := if os.user_os() == 'windows' { 'ffmpeg.exe' } else { 'ffmpeg' }
	ffprobe_name := if os.user_os() == 'windows' { 'ffprobe.exe' } else { 'ffprobe' }
	if os.file_name(resolved).to_lower() != ffmpeg_name || !os.is_file(resolved) {
		return error('インストール済みの ffmpeg が見つかりません。')
	}
	sibling := os.join_path(os.dir(resolved), ffprobe_name)
	if !os.is_file(sibling) || os.dir(os.real_path(sibling)) != os.dir(resolved) {
		return error('ffmpeg と同じフォルダーに ffprobe が必要です。')
	}
	a := ffmpeg_version(job, resolved, 'ffmpeg')!
	b := ffmpeg_version(job, sibling, 'ffprobe')!
	if a != b {
		return error('ffmpeg と ffprobe は同一バージョンを使用してください。')
	}
	return FFmpegTools{ ffmpeg: resolved, ffprobe: sibling }
}

fn ffmpeg_version(job &FFmpegJob, path string, kind string) !string {
	text := run_ffmpeg_child(job, path, ['-version'], 32 * 1024, 3 * time.second) or {
		return error('インストール済みの ${kind} を起動できません。')
	}
	words := text.all_before('\n').fields()
	if words.len < 3 || words[0] != kind || words[1] != 'version' {
		return error('インストール済みの ${kind} を識別できません。')
	}
	configuration := text.split_into_lines().filter(it.starts_with('configuration:'))
	if configuration.len != 1 {
		return error('インストール済みの ${kind} のビルド設定を確認できません。')
	}
	return words[2] + '\n' + configuration[0]
}

fn run_ffmpeg_child(job &FFmpegJob, executable string, args []string, cap int, timeout time.Duration) !string {
	$if windows {
		return run_ffmpeg_platform(job, executable, args, cap, timeout)
	} $else {
		return run_ffmpeg_posix(job, executable, args, cap, timeout)
	}
}

fn run_ffmpeg_posix(job &FFmpegJob, executable string, args []string, cap int, timeout time.Duration) !string {
	job.check()!
	mut child := os.new_process(executable)
	child.create_no_window = true
	child.set_args(args)
	child.set_environment({
		'LC_ALL':               'C'
		'AV_LOG_FORCE_NOCOLOR': '1'
	})
	child.set_work_folder(os.dir(executable))
	child.set_redirect_stdio()
	child.run()
	defer {
		if child.is_alive() { child.signal_kill() }
		child.wait()
		child.close()
	}
	if child.pid <= 0 {
		return error('FFmpeg の子プロセスを起動できません。')
	}
	start := time.sys_mono_now()
	mut output := []u8{cap: 4096}
	for {
		job.check()!
		if time.sys_mono_now() - start >= u64(timeout) {
			return error('FFmpeg の子プロセスがタイムアウトしました。')
		}
		chunk := child.stdout_read()
		if chunk.len > cap - output.len {
			return error('FFmpeg の出力が上限を超えました。')
		}
		output << chunk.bytes()
		// Drain diagnostics without retaining or displaying executable arguments,
		// ephemeral relay paths, or untrusted metadata.
		discarded := child.stderr_read().len
		if chunk == '' && discarded == 0 {
			if !child.is_alive() && !child.is_pending(.stdout) { break }
			time.sleep(5 * time.millisecond)
		}
	}
	child.wait()
	if child.code != 0 {
		return error('FFmpeg の子プロセスが終了コード ${child.code} を返しました。')
	}
	return output.bytestr()
}
