"""Dispatch synthetic Win32 IME lifecycle messages to a disposable guest catalog.

Inline cases supply UTF-16 data to a test-only build. They do not select an IME,
change a keyboard layout or use the clipboard. Only the hosted selection case
uses SendInput for Ctrl+A, after the disposable visitor window has focus.
"""

from argparse import ArgumentParser
import ctypes as c
from ctypes import wintypes as w
import os
from pathlib import Path
import subprocess
import tempfile
import time
from types import SimpleNamespace

from windows_mf_gui import Probe
from windows_presentation import Desktop, Screen
from windows_visitor import decoys, verify_decoys
from windows_visitor_input import ctrl
from windows_watch_gui import upstream
from windows_watch_stream_gui import key


WM_IME_STARTCOMPOSITION = 0x010D
WM_IME_ENDCOMPOSITION = 0x010E
WM_IME_COMPOSITION = 0x010F
WM_IME_CHAR = 0x0286
GCS_COMPSTR = 0x0008
VK_PROCESSKEY = 0xE5
ENTER_SCAN = 0x1C
ESCAPE_SCAN = 0x01
BACKSPACE_SCAN = 0x0E


def ink(desk, hwnd, left, center):
    """Dark text on the hosted D3D11 search interior. Never capture a desktop image."""
    assert desk.user.GetForegroundWindow() == hwnd
    point = w.POINT(left, center - 13)
    assert desk.user.ClientToScreen(hwnd, c.byref(point))
    screen = Screen(desk, 100, 26)
    try:
        assert desk.gdi.BitBlt(screen.mem, 0, 0, 100, 26, screen.dc, point.x, point.y, 0x00CC0020)
        return {(x, y) for y in range(26) for x in range(100)
                if (desk.gdi.GetPixel(screen.mem, x, y) & 255) < 160}
    finally:
        screen.close()


def resize(desk, hwnd, probe):
    user = desk.user
    user.SetWindowPos.argtypes = (w.HWND, w.HWND, c.c_int, c.c_int, c.c_int, c.c_int, w.UINT)
    user.SetWindowPos.restype = w.BOOL
    user.GetDpiForWindow.argtypes, user.GetDpiForWindow.restype = (w.HWND,), w.UINT
    original, client, origin = w.RECT(), w.RECT(), w.POINT()
    assert user.GetClientRect(hwnd, c.byref(original))
    assert user.SetWindowPos(hwnd, None, 91, 67, 826, 588, 0x14)  # no Z-order or activation change
    probe.until(lambda: user.GetClientRect(hwnd, c.byref(client))
                and client.right != original.right and client.bottom != original.bottom or None)
    assert user.ClientToScreen(hwnd, c.byref(origin)) and origin.x > 60 and origin.y > 50
    assert user.GetForegroundWindow() == hwnd
    print(f'Hosted guest resize: {original.right}x{original.bottom} to '
          f'{client.right}x{client.bottom}, client origin=({origin.x},{origin.y}), '
          f'actual window DPI={user.GetDpiForWindow(hwnd)}', flush=True)


def inline(case, desk, hwnd, probe, requests, coords):
    x, y = map(int, coords[:2])
    replacing = case == 'inline-replace'
    geometry = case == 'inline-geometry'
    if geometry:
        resize(desk, hwnd, probe)
    # At the workflow's standard 1020x710 layout the query starts near 80.
    # Exclude the prefix and the blinking caret. Take only the field interior.
    def sample():
        return ink(desk, hwnd, x - (275 if geometry else 295), y)

    def rendered(delta):
        pixels = sample() - baseline
        return len(pixels) if len({x for x, y in pixels}) >= delta else None

    def mark():
        desk.post(hwnd, WM_IME_STARTCOMPOSITION)
        desk.post(hwnd, WM_IME_COMPOSITION, 0xE003 if replacing else 0xE001, GCS_COMPSTR | 0x80)

    for ch in ('試験' if replacing else '合成グ' if geometry else '合成'):
        desk.post(hwnd, 0x0102, ord(ch), 1)
    probe.until(lambda: len(sample()) < 8 or None, 4)
    baseline = sample()
    if geometry:
        key(desk, hwnd, 0x25, 0x14b)  # Left before グ; commit only タ here
    if replacing:
        ctrl(desk, hwnd, 'A')
        probe.until(lambda: probe.rows('catalog-test-shortcut') or None)
    mark()
    try:
        pixels = probe.until(lambda: rendered(22), 3)
    except AssertionError as err:
        raise AssertionError('No inline preedit appeared inside the query field') from err
    assert len(probe.rows('catalog-request')) == 1 and not requests
    key(desk, hwnd, VK_PROCESSKEY, BACKSPACE_SCAN)
    if case in ('inline-cancel', 'inline-click', 'inline-blur'):
        if case == 'inline-blur':
            desk.post(hwnd, 0x0008)  # WM_KILLFOCUS, without an IME cancel or end
        elif case == 'inline-click':
            desk.click(hwnd, x, y)
        else:
            key(desk, hwnd, VK_PROCESSKEY, ESCAPE_SCAN)
            desk.post(hwnd, WM_IME_COMPOSITION, 0, 0)
            desk.post(hwnd, WM_IME_ENDCOMPOSITION)
        probe.until(lambda: len(sample() - baseline) < 8 or None, 3)
        if case == 'inline-blur':
            desk.post(hwnd, 0x0007)  # WM_SETFOCUS
        mark()
        probe.until(lambda: rendered(22), 3)
    key(desk, hwnd, VK_PROCESSKEY, ENTER_SCAN)
    # The fixture also requires IMR_QUERYCHARPOSITION for both ends of the
    # visible composition and its cursor, including the 125% scale control.
    result = 0xE004 if replacing else 0xE003 if geometry else 0xE002
    desk.post(hwnd, WM_IME_COMPOSITION, result, 0x800)
    if case == 'inline-duplicate':
        for ch in 'タグ':
            desk.post(hwnd, WM_IME_CHAR, ord(ch), 1)
    desk.post(hwnd, WM_IME_ENDCOMPOSITION)
    probe.until(lambda: len(sample() - baseline) < 60 or None, 3)
    print(f'{case}: added query ink pixels={pixels}, no premature submission', flush=True)


def exercise(case, desk, hwnd, probe, requests):
    def control(name):
        return next((row[1:] for row in reversed(probe.rows('catalog-shell-control'))
                     if row[0] == 'catalog-' + name), None)

    def panel():
        return probe.rows('catalog-shell')[-1][0]

    def begin():
        desk.post(hwnd, WM_IME_STARTCOMPOSITION)
        desk.post(hwnd, WM_IME_COMPOSITION, 0, GCS_COMPSTR)

    def cancel():
        desk.post(hwnd, WM_IME_COMPOSITION, 0, 0)
        desk.post(hwnd, WM_IME_ENDCOMPOSITION)

    def committed(text):
        for char in text:
            desk.post(hwnd, WM_IME_CHAR, ord(char), 1)

    def counts():
        return len(probe.rows('catalog-request')), requests.count('search')

    def quiet(expected, stage):
        time.sleep(.35)
        assert counts() == expected, f'{stage} submitted unexpectedly, counts={counts()}'

    coords = probe.until(lambda: next(iter(probe.rows('catalog-controls')), None))
    if case == 'inactive':
        settings = probe.until(lambda: control('settings'))
        desk.click(hwnd, *map(int, settings))
        probe.until(lambda: panel() == 'settings' and control('settings') != settings or None)
        begin()
        key(desk, hwnd, VK_PROCESSKEY, ESCAPE_SCAN)
        cancel()
        quiet((0, 0), 'inactive field')
        assert panel() == 'settings', 'IME-owned Escape navigated away from settings'
        key(desk, hwnd, 0x1B, ESCAPE_SCAN)
        probe.until(lambda: panel() == 'search' and control('settings') == settings or None)

    # Select exact-tag mode while empty. This records idle, with no HTTP request.
    desk.click(hwnd, *map(int, coords[6:8]))
    probe.until(lambda: probe.rows('catalog-request') == [['idle', '0']] or None)
    desk.click(hwnd, *map(int, coords[:2]))
    time.sleep(.2)
    if case.startswith('inline-'):
        inline(case, desk, hwnd, probe, requests, coords)
        quiet((1, 0), 'inline commit')
    else:
        begin()
        committed('合成')
        desk.post(hwnd, WM_IME_ENDCOMPOSITION)
        begin()
        quiet((1, 0), 'intermediate composition')
        if case == 'commit':
            key(desk, hwnd, VK_PROCESSKEY, ENTER_SCAN)
            quiet((1, 0), 'conversion Enter before result')
        if case in ('cancel', 'edit'):
            if case == 'edit':
                key(desk, hwnd, VK_PROCESSKEY, BACKSPACE_SCAN)
            key(desk, hwnd, VK_PROCESSKEY, ESCAPE_SCAN)
            cancel()
            quiet((1, 0), 'cancel')
            begin()
        committed('タグ')
        desk.post(hwnd, WM_IME_ENDCOMPOSITION)
        if case == 'late':
            key(desk, hwnd, VK_PROCESSKEY, ENTER_SCAN)
        quiet((1, 0), 'commit')

    # Only ordinary Enter submits. The fixture accepts exactly 合成タグ, so
    # leaked preedit, erased prefix and duplicate committed text also fail.
    for nth in (1, 2):
        key(desk, hwnd, 0x0D, ENTER_SCAN)
        probe.until(lambda: len(probe.rows('catalog-response')) >= nth or None)
        assert probe.rows('catalog-response') == [['ready', '0', '1']] * nth, (
            'expected exact committed tag once per ordinary Enter')
        quiet((1 + nth, nth), 'ordinary Enter')
    assert not probe.rows('gui-child')


def run_case(launcher, case, work):
    work.mkdir()
    desk = Desktop()
    env = dict(os.environ, NICO_WATCH_UI_TRACE=str(work / 'catalog.trace'))
    state = decoys(work, env)
    with upstream({}, catalog=True) as (port, requests, pairs):
        process = subprocess.Popen([launcher, '--watch-ui-fixture', str(port), '--gui-stream',
                                    '--visitor'], env=env, stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL)
        probe = Probe(work / 'catalog.trace', process)
        hwnd = None
        try:
            pid, store, login = probe.until(lambda: next(iter(probe.rows('visitor-probe')), None))
            assert (store, login) == ('0', '0')
            hwnd = probe.until(lambda: desk.window(SimpleNamespace(pid=int(pid))))
            desk.user.SetForegroundWindow(hwnd)
            probe.until(lambda: desk.user.GetForegroundWindow() == hwnd or None)
            exercise(case, desk, hwnd, probe, requests)
            assert not pairs
        finally:
            if hwnd and process.poll() is None:
                desk.post(hwnd, 0x0010)
            try:
                code = process.wait(timeout=10)
                if code:
                    print(f'Synthetic visitor exit {code:#x}, '
                          f'started={bool(probe.rows("visitor-probe"))}, '
                          f'layout={bool(probe.rows("catalog-controls"))}', flush=True)
                assert not code, f'Guest quit unexpectedly, {code:#x}'
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=5)
                raise
            verify_decoys(state)


def main():
    if (os.name != 'nt' or os.environ.get('GITHUB_ACTIONS') != 'true'
            or os.environ.get('V_INPUT_TEST_HOST') != 'github-hosted'
            or os.environ.get('RUNNER_OS') != 'Windows' or not __debug__):
        raise SystemExit('Disposable GitHub-hosted Windows runner with assertions required')
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('launcher', type=Path)
    launcher = parser.parse_args().launcher.resolve(strict=True)
    assert launcher.name == 'Start-Visitor.exe'
    failed = []
    with tempfile.TemporaryDirectory() as root:
        for case in ('ordinary', 'commit', 'late', 'cancel', 'edit', 'inactive',
                     'inline-commit', 'inline-cancel', 'inline-click', 'inline-duplicate',
                     'inline-replace', 'inline-geometry', 'inline-blur'):
            try:
                run_case(launcher, case, Path(root) / case)
            except AssertionError as error:
                print(f'Composition {case}: FAIL {error}', flush=True)
                failed.append(case)
            else:
                print(f'Composition {case}: PASS, 2 ordinary submits, 2 exact responses', flush=True)
    assert not failed, f'Composition failures: {failed}'


if __name__ == '__main__':
    main()
