"""Build comparable Linux x64 app/probe pairs with isolated V caches."""

import argparse
import json
import os
from pathlib import Path
import shlex
import subprocess
import time


def build(command, env, log):
    print(f'Building {log.parent.name}/{log.stem}', flush=True)
    start = time.monotonic()
    with log.open('w+') as output:
        output.write(shlex.join(command) + '\n')
        output.flush()
        with subprocess.Popen(command, env=env, stdout=output, stderr=subprocess.STDOUT) as child:
            _, status, usage = os.wait4(child.pid, 0)
            child.returncode = os.waitstatus_to_exitcode(status)
            if child.returncode:
                raise RuntimeError(f'{log}: build exited {child.returncode}')
    return {'wall_seconds': time.monotonic() - start,
            'cpu_seconds': usage.ru_utime + usage.ru_stime, 'peak_process_rss_kib': usage.ru_maxrss}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('v052', 'v053', 'ui052', 'ui053', 'output'):
        parser.add_argument('--' + name, type=Path, required=True)
    parser.add_argument('--variant', action='append',
                        choices=('v052', 'v053', 'v053-nocache', 'v053-nocache-lto'))
    args = parser.parse_args()
    variants = {
        'v052': (args.v052, args.ui052, ['-cflags', '-fno-lto'], ['-d', 'legacy_sokol_audio_abi']),
        'v053': (args.v053, args.ui053, ['-cflags', '-fno-lto'], []),
        'v053-nocache': (args.v053, args.ui053, ['-nocache', '-cflags', '-fno-lto'], []),
        'v053-nocache-lto': (args.v053, args.ui053, ['-nocache', '-cflags', '-flto'], []),
    }
    root = Path.cwd()
    args.output.mkdir(parents=True, exist_ok=True)
    for label in args.variant or variants:
        compiler, ui, flags, abi_flags = variants[label]
        target = args.output.resolve() / label
        target.mkdir()
        for directory in ('modules', 'tmp', 'v3cache', 'vcache', 'xdg'):
            (target / directory).mkdir()
        (target / 'modules' / 'ui').symlink_to(ui.resolve(), target_is_directory=True)
        env = dict(os.environ, VMODULES=str(target / 'modules'), V3CACHE=str(target / 'v3cache'),
                   VCACHE=str(target / 'vcache'), XDG_CACHE_HOME=str(target / 'xdg'),
                   TMPDIR=str(target / 'tmp'))
        search = f'{root}/modules|@vlib|@vmodules'
        common = [str(compiler.resolve()), '-prod', '-cc', 'gcc', *flags, '-path', search]
        app = [*common, '-showcc', '-d', 'demo_audio', '-d', 'stream_trace',
               '-d', 'builtin_writeln_should_write_at_once', *abi_flags, '-o', str(target / 'desktop'),
               'cmd/niconico-desktop-v']
        times = {}
        for phase in ('initial', 'rebuild'):
            times[phase] = build(app, env, target / f'{phase}.log')
            (target / 'build.json').write_text(json.dumps(times, indent=2) + '\n')
        # Trace the probe separately to audit every GCC command, including cached objects.
        probe = ['strace', '-f', '-qq', '-e', 'trace=execve', '-s', '32768', '-o', str(target / 'gcc.log'),
                 *common, '-o', str(target / 'probe'), 'tests/standard_vod/probe']
        # Use a fresh cache so the audit sees the media and builtin object compilation.
        (target / 'probe-cache').mkdir()
        (target / 'probe-vcache').mkdir()
        build(probe, dict(env, V3CACHE=str(target / 'probe-cache'),
                          VCACHE=str(target / 'probe-vcache')), target / 'probe.log')


if __name__ == '__main__':
    main()
