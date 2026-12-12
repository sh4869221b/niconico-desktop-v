"""Hosted desktop only. Drive the unchanged, digest-locked Run-Local.cmd package."""
import ctypes
from ctypes import wintypes as w
import json
import os
from pathlib import Path
import subprocess
import sys
import time
from types import SimpleNamespace

from windows_presentation import Desktop, Screen


def check(folder, stage, work):
    assert os.name == 'nt' and os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted'
    work.mkdir()
    system = Path(os.environ['SystemRoot']) / 'System32'
    env = dict(os.environ)
    for name in ('HOME', 'APPDATA', 'LOCALAPPDATA', 'USERPROFILE', 'TEMP', 'TMP', 'XDG_CACHE_HOME'):
        env[name] = str(work)
    app = folder / 'NiconicoDesktopV-GUI.exe'
    meter = stage / 'MeasureAudio.exe'
    desk = Desktop()
    launcher = subprocess.Popen([system / 'cmd.exe', '/d', '/c', 'Run-Local.cmd'],
                                cwd=folder, env=env)
    hwnd = None
    surface = None
    try:
        query = (f'$p=Get-CimInstance Win32_Process -Filter "ParentProcessId={launcher.pid}" | '
                 'Where-Object {$_.Name -eq "NiconicoDesktopV-GUI.exe" -and '
                 '$_.CommandLine -like "*--local-video"}; '
                 'if ($p) { $p.ProcessId; (Get-Process -Id $p.ProcessId).StartTime.ToFileTimeUtc() }')
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline and launcher.poll() is None:
            lines = subprocess.check_output([system / 'WindowsPowerShell/v1.0/powershell.exe',
                                             '-NoProfile', '-Command', query], text=True, timeout=10).split()
            if len(lines) == 2 and all(value.isdecimal() for value in lines):
                pid, created = lines
                hwnd = desk.window(SimpleNamespace(pid=int(pid)))
                if hwnd:
                    break
            time.sleep(.25)
        assert hwnd
        desk.user.SetForegroundWindow(hwnd)
        area = w.RECT()
        assert desk.user.GetClientRect(hwnd, ctypes.byref(area))
        assert (area.right, area.bottom) == (980, 630), (area.right, area.bottom)
        surface = Screen(desk, 560, 295)
        origin = w.POINT(60, 190)
        assert desk.user.ClientToScreen(hwnd, ctypes.byref(origin))

        def picture():
            assert launcher.poll() is None and desk.user.GetForegroundWindow() == hwnd
            assert desk.gdi.BitBlt(surface.mem, 0, 0, 560, 295, surface.dc, origin.x, origin.y, 0x00CC0020)
            return tuple(desk.gdi.GetPixel(surface.mem, x, y) for y in range(0, 295, 11)
                         for x in range(0, 560, 17))

        time.sleep(.8)
        desk.click(hwnd, 185, 31)
        for ch in str(stage / 'tone.mp4'):
            desk.post(hwnd, 0x0102, ord(ch), 1)
        desk.post(hwnd, 0x0100, 13, 0x001c0001)
        desk.post(hwnd, 0x0101, 13, 0xc01c0001)
        start = time.monotonic()
        while len(set(picture())) < 30:
            assert time.monotonic() - start < 20, 'no synthetic video colors'
            time.sleep(.15)
        time.sleep(.6)
        previous = picture()
        begin = time.monotonic()
        measurement = subprocess.Popen([meter, 'capture', app, pid, created, 'steady'],
                                       stdout=subprocess.PIPE, text=True)
        observed = 0
        while time.monotonic() - begin < 122:
            time.sleep(2.3)
            current = picture()
            assert len(set(current)) > 30 and current != previous, ('no picture progress', observed)
            previous = current
            observed += 1
        print(f'Stock MP4 Run-Local.cmd moving picture samples={observed} elapsed={time.monotonic()-begin:.2f}s',
              flush=True)
        row = json.loads(measurement.communicate(timeout=12)[0])
        print('Stock process meter', row, flush=True)
        assert row['result'] == measurement.returncode
        if row['result'] == 3:
            print('No render capability. Software audio and sound unverified.', flush=True)
        else:
            assert row['result'] == 0, 'strict capture failed or incomplete'
        desk.click(hwnd, 325, 300)
        time.sleep(.7)
        still = picture()
        time.sleep(1.3)
        assert picture() == still
        desk.click(hwnd, 325, 300)
        time.sleep(1.1)
        assert picture() != still
        print('Stock video paused and resumed', flush=True)
    finally:
        if surface:
            surface.close()
        if hwnd and launcher.poll() is None:
            desk.post(hwnd, 0x0010)
        assert launcher.wait(timeout=12) == 0


if __name__ == '__main__':
    check(*(Path(arg).resolve() for arg in sys.argv[1:]))
