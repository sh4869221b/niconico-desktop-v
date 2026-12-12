"""Only on an empty hosted runner. Never browse, read WebView data or submit a query."""
import ctypes as c
from ctypes import wintypes as w
from hashlib import file_digest
import json
import os
from pathlib import Path
import re
import subprocess
import time
from types import SimpleNamespace

from windows_presentation import Desktop, Screen


def digest(path):
    with path.open('rb') as stream:
        return file_digest(stream, 'sha256').hexdigest()


def verify(folder):
    source = '15d1e5fac3b641a8795543ae00d86c1047f84db4'
    assert (folder / 'BUILD.txt').read_text(encoding='utf-8').splitlines()[0] == 'Source ' + source
    sums = folder / 'SHA256SUMS.txt'
    files = {p.relative_to(folder).as_posix() for p in folder.rglob('*') if p.is_file() and p != sums}
    for line in sums.read_text(encoding='utf-8').splitlines():
        sha, name = line.split('  ', 1)
        assert name in files and digest(folder / name) == sha
        files.remove(name)
    assert not files
    print('Verified source', source, 'manifest', digest(sums), 'GUI', digest(folder / 'NiconicoDesktopV-GUI.exe'), flush=True)


def wait(proc, check, label):
    deadline = time.monotonic() + 25
    while time.monotonic() < deadline:
        assert proc.poll() is None, 'Launcher closed early'
        if result := check():
            return result
        time.sleep(.15)
    raise AssertionError('Timed out waiting for ' + label)


def app_window(desk, folder, parent):
    query = (f'Get-CimInstance Win32_Process -Filter "ParentProcessId = {parent}" | '
             'Where-Object { $_.Name -eq "NiconicoDesktopV-GUI.exe" } | '
             'Select-Object ProcessId,ExecutablePath,CommandLine | ConvertTo-Json -Compress')
    value = subprocess.check_output(['pwsh.exe', '-NoProfile', '-NonInteractive', '-Command', query],
                                    stdin=subprocess.DEVNULL, cwd=folder, timeout=10, text=True).strip()
    if not value:
        return
    child = json.loads(value)
    assert isinstance(child, dict), 'Expected a single GUI child'
    exe = folder / 'NiconicoDesktopV-GUI.exe'
    assert exe.samefile(child['ExecutablePath']), 'Unexpected child path'
    # START can insert extra whitespace between the quoted EXE and its argument.
    args = re.fullmatch(r'(?:"[^"]+"|\S+)(\s+)--gui-stream', child['CommandLine'].strip())
    assert args, 'Expected only --gui-stream'
    pid = child['ProcessId']
    if hwnd := desk.window(SimpleNamespace(pid=pid)):
        print('Verified argument count 1, separator width', len(args[1]), flush=True)
        return hwnd, pid


def roots(local):
    # Compare the two app-created directory objects only. No WebView subpaths.
    ids = []
    for name in ('NiconicoDesktopV', 'NiconicoDesktopV-WebView2'):
        path = local / name
        if not path.is_dir():
            return
        data = path.lstat()
        assert data.st_ino and not data.st_file_attributes & 0x400
        ids.append((data.st_dev, data.st_ino))
    assert ids[0] != ids[1]
    return ids


def header_width(desk, hwnd):
    # On this fixed layout the account label is the only muted blue text in
    # this row. A width near 5 x 14 px is consistent with 未ログイン.
    # This is a layout observation, never a check of real authentication.
    assert desk.user.GetForegroundWindow() == hwnd
    origin = w.POINT(565, 68)
    assert desk.user.ClientToScreen(hwnd, c.byref(origin))
    area = Screen(desk, 360, 35)
    try:
        assert desk.gdi.BitBlt(area.mem, 0, 0, 360, 35, area.dc, origin.x, origin.y, 0x00CC0020)
        ink = []
        for x in range(360):
            for y in range(35):
                pixel = desk.gdi.GetPixel(area.mem, x, y)
                rgb = (pixel & 255, pixel >> 8 & 255, pixel >> 16 & 255)
                if all(abs(a-b) <= 6 for a, b in zip(rgb, (70, 88, 114))):
                    ink.append(x)
                    break
        return ink[-1] - ink[0] + 1 if ink else 0
    finally:
        area.close()


def saved(path, expected):
    if not path.is_file():
        return False
    doc = json.loads(path.read_text(encoding='utf-8'))
    assert doc['version'] == 1 and not doc['history'] and not doc['bookmarks']
    return [item['key']['text'] for item in doc['searches']] == expected


def launch(folder, local, desk, expected, prior):
    library = local / 'NiconicoDesktopV/library.json'
    proc = subprocess.Popen(['cmd.exe', '/d', '/c', 'Run-GUI.cmd'], cwd=folder,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    hwnd = None
    try:
        time.sleep(1)
        hwnd, pid = wait(proc, lambda: app_window(desk, folder, proc.pid), 'stock --gui-stream')
        print('Verified stock child', pid, flush=True)
        desk.user.SetForegroundWindow(hwnd)
        wait(proc, lambda: desk.user.GetForegroundWindow() == hwnd, 'foreground')
        rect = w.RECT()
        assert desk.user.GetClientRect(hwnd, c.byref(rect))
        assert (rect.right, rect.bottom) == (1020, 710)
        identity = wait(proc, lambda: roots(local), 'separate app and WebView directories')
        if prior:
            assert identity == prior and saved(library, expected[1:])
        else:
            assert not library.exists()
        widths = set()

        def settled():
            width = header_width(desk, hwnd)
            if width not in widths:
                print('Header ink span (px)', width, flush=True)
                widths.add(width)
            return width if 59 <= width <= 72 else None

        width = wait(proc, settled, 'short signed-out label')
        # Type in the query field and use only the local Save button below
        # the header. No Enter, search action, sign-in window or clipboard.
        desk.click(hwnd, 250, 36)
        time.sleep(.25)
        for char in expected[0]:
            desk.post(hwnd, 0x0102, ord(char), 1)
        time.sleep(.4)
        desk.click(hwnd, 277, 131)
        wait(proc, lambda: saved(library, expected), 'local synthetic search save')
        assert settled() == width
        desk.post(hwnd, 0x0010)
        assert proc.wait(timeout=12) == 0
        assert roots(local) == identity and saved(library, expected)
        print('Run-GUI.cmd --gui-stream child', pid, 'saved', len(expected),
              'same roots', bool(prior), 'launcher exit', proc.returncode, flush=True)
        return identity
    finally:
        if proc.poll() is None and hwnd:
            desk.post(hwnd, 0x0010)
            proc.wait(timeout=12)


def main():
    if not (__debug__ and os.name == 'nt' and os.getenv('GITHUB_ACTIONS') == 'true'
            and os.getenv('V_TEST_HOST') == 'github-hosted'
            and os.getenv('GITHUB_REPOSITORY') == 'sh4869221b/niconico-desktop-v'
            and os.getenv('GITHUB_REF') == 'refs/heads/qa/v-stock-start-66b29a7'):
        raise SystemExit('Dedicated hosted job required')
    assert not any(k.startswith(('WEBVIEW2_', 'NICONICO_')) for k in os.environ)
    local = Path(os.environ['LOCALAPPDATA'])
    assert local.is_absolute() and local.is_dir()
    names = ('NiconicoDesktopV', 'NiconicoDesktopV-WebView2', 'NiconicoDesktopV-Portable',
             'NiconicoDesktopV-WebView2-Portable', 'niconico-desktop-v-fixture',
             'NiconicoDesktopV-GUI-Trial')
    assert not any(os.path.lexists(local / name) for name in names), 'Require clean runner'
    folder = Path(os.environ['RUNNER_TEMP']) / 'Stock GUI'
    verify(folder)
    # Require working process attribution before starting a stock GUI.
    subprocess.run(['pwsh.exe', '-NoProfile', '-NonInteractive', '-Command',
                    'if (Get-CimInstance Win32_Process -ErrorAction Stop -Filter '
                    "\"Name='NiconicoDesktopV-GUI.exe'\") { exit 1 }"],
                   check=True, stdin=subprocess.DEVNULL, timeout=15)
    print('Clean host, process lookup ready', flush=True)
    desk = Desktop()
    first = launch(folder, local, desk, ['localone'], None)
    launch(folder, local, desk, ['localtwo', 'localone'], first)
    assert not any(os.path.lexists(local / name) for name in names[2:])
    print('Two stock launches, two distinct stable roots, local-only saved searches, no fixture or portable store')


if __name__ == '__main__':
    main()
