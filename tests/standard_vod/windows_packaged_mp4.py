"""Observe normal local playback in an unmodified, verified Windows ZIP executable."""
from collections import Counter
import ctypes as c
from ctypes import wintypes as w
import json
import os
from pathlib import Path
import subprocess
import sys
import time
from types import SimpleNamespace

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


def seek_track(desktop, hwnd, rect):
    # Locate the seek track using its theme colors in the bottom control row.
    # The clock and volume controls sit to the right of this crop.
    x0, y0, width, height = 185, rect.bottom - 148, 275, 146
    point = w.POINT(x0, y0)
    assert desktop.user.ClientToScreen(hwnd, c.byref(point))
    screen = Screen(desktop, width, height)
    try:
        assert desktop.gdi.BitBlt(screen.mem, 0, 0, width, height, screen.dc,
                                  point.x, point.y, 0x00CC0020)
        rows = []
        bands = {}
        for y in range(height):
            pixels = [desktop.gdi.GetPixel(screen.mem, x, y) & 0xffffff
                      for x in range(8, width, 10)]
            colors = Counter(pixels)
            if len(colors) > 1:
                bands[hex(pixels[3]), hex(pixels[-2])] = y0 + y
            active = pixels.count(0xf6e8da)  # Filled part of the seek track.
            if active >= 4 and pixels[-2:] == [0xffffff, 0xffffff]:
                rows.append(y)
        assert rows and rows[-1] - rows[0] < 20, (rect.right, rect.bottom, rows, bands)
        return x0 + 14, y0 + rows[len(rows) // 2]
    finally:
        screen.close()


def wait_for(test, proc, label, seconds=12):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        assert proc.poll() is None, (label, proc.returncode)
        if result := test():
            return result
        time.sleep(.04)
    raise AssertionError(f'Timed out waiting for {label}')


def launch_and_play(bundle, clip, desktop, seek):
    env = dict(os.environ)
    child_info = (
        "Get-CimInstance Win32_Process -Filter \"Name='NiconicoDesktopV-GUI.exe'\" "
        "| Select-Object ProcessId,ExecutablePath,ParentProcessId | ConvertTo-Json -Compress"
    )
    proc = subprocess.Popen(['cmd.exe', '/d', '/c', 'Run-Local.cmd'], cwd=bundle, env=env)
    start = time.monotonic()
    hwnd = None

    def find_window():
        reply = subprocess.check_output(['powershell.exe', '-NoProfile', '-Command', child_info],
                                        text=True, timeout=8).strip()
        if reply:
            data = json.loads(reply)
            for row in data if isinstance(data, list) else [data]:
                if (row['ParentProcessId'] == proc.pid and row['ExecutablePath']
                        and Path(row['ExecutablePath']).samefile(bundle / 'NiconicoDesktopV-GUI.exe')):
                    if window := desktop.window(SimpleNamespace(pid=row['ProcessId'])):
                        return window, row['ProcessId']

    try:
        hwnd, pid = wait_for(find_window, proc, 'local player from launcher')
        desktop.user.SetForegroundWindow(hwnd)
        wait_for(lambda: desktop.user.GetForegroundWindow() == hwnd, proc, 'focused player')
        rect = w.RECT()
        assert desktop.user.GetClientRect(hwnd, c.byref(rect))
        desktop.click(hwnd, 200, 34)
        for ch in str(clip):
            desktop.post(hwnd, 0x0102, ord(ch), 1)
        desktop.post(hwnd, 0x0100, 13, 0x001c0001)  # Enter in the path field.
        desktop.post(hwnd, 0x0101, 13, 0xc01c0001)
        def await_color(color, seconds=8):
            wait_for(lambda: desktop.user.GetForegroundWindow() == hwnd
                     and video_color(desktop, hwnd) == color, proc, color, seconds)
            return round(time.monotonic() - start, 3)
        red = await_color('red')
        blue = await_color('blue')
        assert .2 < blue - red < 5, (red, blue)
        evidence = {'pid': pid, 'client': [rect.right, rect.bottom], 'red': red, 'blue': blue}
        if seek:
            # The clip stays blue to EOF. Red after a click near the start
            # of the seek track therefore requires an actual backward seek.
            x, y = seek_track(desktop, hwnd, rect)
            print(json.dumps(dict(evidence, seek_click=[x, y])), flush=True)
            desktop.click(hwnd, x, y)
            evidence['red_after_seek'] = await_color('red', 4)
        desktop.post(hwnd, 0x0010)
        assert proc.wait(timeout=10) == 0, proc.returncode
        return dict(evidence, exit_code=proc.returncode)
    finally:
        if proc.poll() is None:
            if hwnd:
                desktop.post(hwnd, 0x0010)
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=5)


def main():
    assert os.environ.get('GITHUB_ACTIONS') == 'true'
    assert os.environ.get('V_INPUT_TEST_HOST') == 'github-hosted'
    bundle, clip = (Path(x).resolve(strict=True) for x in sys.argv[1:])
    assert clip.is_file() and clip.suffix == '.mp4'
    desktop = Desktop()
    first = launch_and_play(bundle, clip, desktop, seek=False)
    print(json.dumps(first), flush=True)
    reopened = launch_and_play(bundle, clip, desktop, seek=True)
    assert first['pid'] != reopened['pid']
    print(json.dumps(reopened), flush=True)


if __name__ == '__main__':
    main()
