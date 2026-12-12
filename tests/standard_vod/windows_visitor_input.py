"""Exercise the real guest query field only on a disposable hosted runner.

The only clipboard producer besides the app writes a fixed synthetic value.
The harness never reads, logs or restores clipboard contents.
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
from windows_presentation import Desktop
from windows_visitor import decoys, verify_decoys
from windows_watch_gui import upstream

TAG = '合成タグ'


class Key(c.Structure):
    _fields_ = [('vk', w.WORD), ('scan', w.WORD), ('flags', w.DWORD),
                ('time', w.DWORD), ('extra', c.c_size_t)]


class Payload(c.Union):
    _fields_ = [('key', Key), ('mouse_space', c.c_byte * 32)]


class Input(c.Structure):
    _fields_ = [('kind', w.DWORD), ('payload', Payload)]


def send(desk, hwnd, keys):
    if desk.user.GetForegroundWindow() != hwnd:
        raise RuntimeError('synthetic search window lost foreground')
    assert c.sizeof(Input) == 40  # Windows x64 INPUT
    events = (Input * len(keys))(*(Input(1, Payload(key=k)) for k in keys))
    inject = desk.user.SendInput
    inject.argtypes, inject.restype = (w.UINT, c.POINTER(Input), c.c_int), w.UINT
    if inject(len(events), events, c.sizeof(Input)) != len(events):
        raise RuntimeError('hosted input unavailable')


def ctrl(desk, hwnd, letter):
    # Posting WM_KEYDOWN alone does not update GetKeyState(VK_CONTROL).
    # Sokol uses the hardware scan code from lParam, not the virtual key.
    scan = {'A': 0x1e, 'C': 0x2e, 'V': 0x2f}[letter]
    send(desk, hwnd, [Key(0, 0x1d, 8), Key(0, scan, 8),
                      Key(0, scan, 10), Key(0, 0x1d, 10)])


def prepare_clipboard(desk, case):
    # Use an invisible message-only window as owner. Avoid starting a second
    # shell, its startup timeout, and any shell-dependent conversion of text.
    user = desk.user
    kernel = c.WinDLL('kernel32', use_last_error=True)
    for dll, name, result, args in (
        (user, 'CreateWindowExW', w.HWND, [w.DWORD, w.LPCWSTR, w.LPCWSTR, w.DWORD,
                                           c.c_int, c.c_int, c.c_int, c.c_int,
                                           w.HWND, w.HMENU, w.HINSTANCE, c.c_void_p]),
        (user, 'DestroyWindow', w.BOOL, [w.HWND]),
        (user, 'OpenClipboard', w.BOOL, [w.HWND]),
        (user, 'EmptyClipboard', w.BOOL, []),
        (user, 'CloseClipboard', w.BOOL, []),
        (user, 'SetClipboardData', w.HANDLE, [w.UINT, w.HANDLE]),
        (kernel, 'GlobalAlloc', w.HGLOBAL, [w.UINT, c.c_size_t]),
        (kernel, 'GlobalLock', c.c_void_p, [w.HGLOBAL]),
        (kernel, 'GlobalUnlock', w.BOOL, [w.HGLOBAL]),
        (kernel, 'GlobalFree', w.HGLOBAL, [w.HGLOBAL]),
    ):
        function = getattr(dll, name)
        function.restype, function.argtypes = result, args
    seed = c.create_unicode_buffer('placeholder' if case == 'copy' else TAG)
    hwnd = user.CreateWindowExW(0, 'STATIC', None, 0, 0, 0, 0, 0, -3, None, None, None)
    if not hwnd:
        raise c.WinError(c.get_last_error())
    memory = kernel.GlobalAlloc(2, c.sizeof(seed))  # GMEM_MOVEABLE
    try:
        address = kernel.GlobalLock(memory) if memory else None
        if not address:
            raise c.WinError(c.get_last_error())
        c.memmove(address, seed, c.sizeof(seed))
        kernel.GlobalUnlock(memory)
        before = user.GetClipboardSequenceNumber()
        deadline = time.monotonic() + 3
        while not user.OpenClipboard(hwnd):
            if time.monotonic() > deadline:
                raise RuntimeError('synthetic clipboard busy')
            time.sleep(.03)
        try:
            if not user.EmptyClipboard() or not user.SetClipboardData(13, memory):  # CF_UNICODETEXT
                raise c.WinError(c.get_last_error())
            memory = None  # ownership transferred to Windows
        finally:
            user.CloseClipboard()
        assert user.GetClipboardSequenceNumber() != before
    finally:
        if memory:
            kernel.GlobalFree(memory)
        user.DestroyWindow(hwnd)


def run_case(launcher, work, case):
    work.mkdir()
    desk = Desktop()
    if case in ('virtual', 'paste', 'replace', 'replace-wide', 'copy'):
        prepare_clipboard(desk, case)
    env = dict(os.environ, NICO_WATCH_UI_TRACE=str(work / 'catalog.trace'))
    state = decoys(work, env)
    with upstream({}, catalog=True) as (port, requests, pairs):
        diagnostics = work / 'synthetic.log'
        with diagnostics.open('wb') as out:
            process = subprocess.Popen([launcher, '--watch-ui-fixture', str(port), '--gui-stream',
                                        '--visitor'], env=env, stdout=out, stderr=subprocess.STDOUT)
        probe = Probe(work / 'catalog.trace', process)
        hwnd = None
        try:
            pid, store, login = probe.until(lambda: next(iter(probe.rows('visitor-probe')), None))
            assert (store, login) == ('0', '0')
            hwnd = probe.until(lambda: desk.window(SimpleNamespace(pid=int(pid))))
            desk.user.SetForegroundWindow(hwnd)
            probe.until(lambda: desk.user.GetForegroundWindow() == hwnd or None)
            coords = probe.until(lambda: next(iter(probe.rows('catalog-controls')), None))
            desk.click(hwnd, *map(int, coords[:2]))
            time.sleep(.2)
            if case in ('char', 'ime-result'):
                # Conversion result only. No keyboard layout or IME is installed or switched.
                for ch in TAG:
                    desk.post(hwnd, 0x0102 if case == 'char' else 0x0286, ord(ch), 1)
            elif case == 'unicode':
                send(desk, hwnd, [Key(0, ord(ch), flags) for ch in TAG for flags in (4, 6)])
            elif case == 'virtual':
                send(desk, hwnd, [Key(17), Key(86), Key(86, 0, 2), Key(17, 0, 2)])
            else:
                prefill = {'replace': 'x', 'replace-wide': 'x日本', 'copy': TAG}
                if case in prefill:
                    for ch in prefill[case]:
                        desk.post(hwnd, 0x0102, ord(ch), 1)
                    time.sleep(.2)
                    ctrl(desk, hwnd, 'A')
                if case == 'copy':
                    before = desk.user.GetClipboardSequenceNumber()
                    ctrl(desk, hwnd, 'C')
                    probe.until(lambda: desk.user.GetClipboardSequenceNumber() != before or None)
                    send(desk, hwnd, [Key(0, 0x0e, 8), Key(0, 0x0e, 10)])  # backspace
                    time.sleep(.2)
                ctrl(desk, hwnd, 'V')
            # Let real keyboard input drain before posting a mouse click. A
            # successful exact tag request proves the whole string arrived once.
            time.sleep(.35)
            assert not probe.rows('catalog-request') and not requests
            desk.click(hwnd, *map(int, coords[6:8]))
            request = probe.until(lambda: next(iter(probe.rows('catalog-request')), None))
            if request[0] != 'loading':
                return False
            result = probe.until(lambda: next(iter(probe.rows('catalog-response')), None))
            return (result == ['ready', '0', '1'] and requests.count('search') == 1
                    and not pairs and not probe.rows('gui-child'))
        finally:
            if hwnd and process.poll() is None:
                desk.post(hwnd, 0x0010)
            try:
                code = process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=5)
                raise
            verify_decoys(state)
            recognition = probe.rows('catalog-test-shortcut')
            log = diagnostics.read_bytes()
            error = any(x in log for x in (b'Error creating window!', b'Failed registering class.',
                                           b'SetClipboardData: Failed.'))
            print(f'{case}: shortcuts={recognition.count(["0", "1"])} '
                  f'unmapped={recognition.count(["1", "0"])} clipboard_error={error} exit={code}',
                  flush=True)
            assert code == 0 and not error, f'visitor input failed during {case}'


def main():
    if (os.name != 'nt' or os.environ.get('GITHUB_ACTIONS') != 'true'
            or os.environ.get('V_INPUT_TEST_HOST') != 'github-hosted'
            or os.environ.get('RUNNER_OS') != 'Windows'):
        raise SystemExit('Disposable GitHub-hosted Windows runner required')
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('launcher', type=Path)
    launcher = parser.parse_args().launcher.resolve(strict=True)
    assert launcher.name == 'Start-Visitor.exe'
    with tempfile.TemporaryDirectory() as root:
        failed = []
        for case in ['char', 'ime-result', 'unicode', 'virtual', 'paste', 'replace', 'replace-wide', 'copy']:
            ok = run_case(launcher, Path(root) / case, case)
            print(f'Guest exact Japanese tag via {case}: {ok}', flush=True)
            if not ok:
                if case == 'virtual':
                    # A zero-scan VK sequence is only a control. If Sokol did
                    # see Ctrl+V its result is just as mandatory as physical V.
                    flags = Probe(Path(root) / case / 'catalog.trace', None).rows('catalog-test-shortcut')
                    if flags.count(['1', '0']) > 0 and ['0', '1'] not in flags:
                        print('Virtual key control had no mapped shortcut', flush=True)
                        continue
                failed.append(case)
        if failed:
            raise AssertionError(f'Guest query input failures: {failed}')


if __name__ == '__main__':
    main()
