"""Observe normal local playback in an unmodified, verified Windows ZIP executable."""
import ctypes as c
from ctypes import wintypes as w
import json
import os
from pathlib import Path
import subprocess
import sys
import time

from windows_presentation import Desktop, Screen


def video_color(desktop, hwnd):
    rect = w.RECT()
    assert desktop.user.GetClientRect(hwnd, c.byref(rect))
    at = w.POINT((rect.right - 32) // 2, (rect.bottom - 32) // 2)
    assert desktop.user.ClientToScreen(hwnd, c.byref(at))
    screen = Screen(desktop, 32, 32)
    try:
        assert desktop.gdi.BitBlt(screen.mem, 0, 0, 32, 32, screen.dc, at.x, at.y, 0x00CC0020)
        pixels = [desktop.gdi.GetPixel(screen.mem, x, y) for x in (4, 16, 28) for y in (4, 16, 28)]
        channels = [(p & 255, (p >> 8) & 255, (p >> 16) & 255) for p in pixels]
        if all(r > 150 and g < 80 and b < 80 for r, g, b in channels):
            return 'red'
        if all(b > 150 and g < 80 and r < 80 for r, g, b in channels):
            return 'blue'
        return None
    finally:
        screen.close()


def main():
    assert os.environ.get('GITHUB_ACTIONS') == 'true'
    assert os.environ.get('V_INPUT_TEST_HOST') == 'github-hosted'
    bundle, clip = (Path(x).resolve(strict=True) for x in sys.argv[1:])
    assert clip.is_file() and clip.suffix == '.mp4'
    desktop = Desktop()
    env = dict(os.environ, FONTCONFIG_FILE=str(bundle / 'fonts.conf'), FONTCONFIG_PATH=str(bundle))
    proc = subprocess.Popen([bundle / 'NiconicoDesktopV-GUI.exe', '--local-video', clip],
                            cwd=bundle, env=env)
    start = time.monotonic()
    hwnd = None
    observed = {}
    try:
        deadline = start + 14
        while time.monotonic() < deadline:
            assert proc.poll() is None, proc.returncode
            if hwnd is None:
                hwnd = desktop.window(proc)
                if hwnd:
                    desktop.user.SetForegroundWindow(hwnd)
            if hwnd and desktop.user.GetForegroundWindow() == hwnd:
                color = video_color(desktop, hwnd)
                if color:
                    observed.setdefault(color, round(time.monotonic() - start, 3))
                    if list(observed) == ['red', 'blue']:
                        break
            time.sleep(.075)
        assert list(observed) == ['red', 'blue'], observed
        assert 0.2 < observed['blue'] - observed['red'] < 5, observed
        desktop.post(hwnd, 0x0010)  # Normal window close.
        assert proc.wait(timeout=10) == 0
        print(json.dumps({'entry': '--local-video', 'visible_colors_at_seconds': observed,
                          'exit_code': proc.returncode}), flush=True)
    finally:
        if proc.poll() is None:
            if hwnd:
                desktop.post(hwnd, 0x0010)
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=5)


if __name__ == '__main__':
    main()
