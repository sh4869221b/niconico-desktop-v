"""Start the staged ordinary app once on a fresh disposable Windows runner."""
import os
from pathlib import Path
import subprocess
import sys
import time

from windows_presentation import Desktop


def main():
    exe = Path(sys.argv[1]).resolve()
    binary = exe.read_bytes()
    for marker in (b'--watch-ui-fixture', b'--official-login-check', b'--synthetic-profile-write',
                   b'NICO_WATCH_UI_TRACE', b'NICO_MF_TEST_TRACE'):
        if marker in binary:
            raise ValueError(f'Probe option compiled into the ordinary build: {marker!r}')
    local = Path(os.environ['LOCALAPPDATA'])
    store = local / 'NiconicoDesktopV-Portable'
    profile = local / 'NiconicoDesktopV-WebView2-Portable'
    existing = tuple(local / name for name in ('NiconicoDesktopV', 'NiconicoDesktopV-WebView2'))
    if any(path.exists() for path in (store, profile, *existing)):
        raise ValueError('Ordinary smoke requires a fresh hosted runner profile')
    environment = {key: value for key, value in os.environ.items()
                   if not key.upper().startswith(('NICO_', 'NICONICO_', 'WEBVIEW2_'))}
    desktop = Desktop()
    process = subprocess.Popen([exe, '--portable'], cwd=exe.parent, env=environment)
    try:
        deadline = time.monotonic() + 28
        while process.poll() is None and time.monotonic() < deadline:
            hwnd = desktop.window(process)
            if hwnd and store.is_dir() and profile.is_dir():
                desktop.post(hwnd, 0x0010)
                if process.wait(timeout=8):
                    raise RuntimeError('Ordinary Windows app did not close cleanly')
                break
            time.sleep(.1)
        else:
            raise RuntimeError('Normal window and isolated state were not both observed')
        if any(path.exists() for path in existing):
            raise RuntimeError('Ordinary profile or library was unexpectedly opened')
        print('Ordinary search window opened and closed; only isolated state directories created')
    finally:
        if process.poll() is None:
            process.kill()
            process.wait(timeout=8)


if __name__ == '__main__':
    main()
