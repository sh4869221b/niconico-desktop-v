"""Print a bounded debugger backtrace for the offline player startup probe."""

from pathlib import Path
import os
import subprocess
import sys


def main():
    debugger, exe, font, trace = map(Path, sys.argv[1:])
    env = dict(os.environ, NICONICO_UI_FONT=str(font), NICO_MF_TEST_TRACE=str(trace))
    process = subprocess.Popen(
        [debugger, '--batch', '-ex', 'set pagination off', '-ex', 'run', '-ex', 'bt 16',
         '--args', exe, '--local-video'],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, encoding='utf-8', errors='replace',
    )
    try:
        output, _ = process.communicate(timeout=25)
    except subprocess.TimeoutExpired:
        subprocess.run(['taskkill', '/F', '/T', '/PID', str(process.pid)], check=False,
                       timeout=6, capture_output=True)
        output, _ = process.communicate(timeout=5)
    print(output[-14_000:])
    if trace.exists():
        print(trace.read_text(encoding='utf-8', errors='replace')[-4000:])


if __name__ == '__main__':
    main()
