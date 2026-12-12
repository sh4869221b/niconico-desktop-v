"""Hosted Windows only. Synthetic app-owned state, no account or user input."""

from argparse import ArgumentParser
from contextlib import contextmanager
import ctypes
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
from zipfile import ZipFile

from catalog_shell import Controls
from windows_gui_zip import digest
from windows_mf_gui import Probe
from windows_presentation import Desktop
from windows_visitor import decoys, snapshot
from windows_watch_gui import VIDEO_ID, upstream


def local_data():
    folder = ctypes.create_unicode_buffer(260)
    assert ctypes.windll.shell32.SHGetFolderPathW(None, 0x1c, None, 0, folder) == 0
    return Path(folder.value)


def run(app, env, *args, success=True):
    result = subprocess.run([app, *args], cwd=app.parent, env=env, timeout=45)
    assert result.returncode == (0 if success else 1), (args[:1], result.returncode)


def junction(path, target):
    subprocess.run(['cmd.exe', '/d', '/c', 'mklink', '/J', path, target],
                   stdout=subprocess.DEVNULL, check=True, timeout=10)


def reject_bad_profiles(app, env, root, ordinary):
    run(app, dict(env, WEBVIEW2_USER_DATA_FOLDER=str(ordinary)), success=False)
    run(app, env, '--portable', success=False)
    # A direct GUI launch with a mismatched profile must fail even after setup.
    junction(root, ordinary)
    run(app, env, success=False)
    root.rmdir()
    root.mkdir()
    run(app, env, success=False)
    root.rmdir()
    print('Override, unsupported entry, junction to synthetic normal profile and unowned root refused',
          flush=True)


@contextmanager
def catalog(app, env, root, *args):
    trace = root / 'catalog.trace'
    trace.unlink(missing_ok=True)
    process = subprocess.Popen([app, *args], cwd=app.parent, env=env)
    probe = Probe(trace, process)
    try:
        pid, = probe.until(lambda: next(iter(probe.rows('qa-catalog')), None))
        ui = Controls(probe, env, None, SimpleNamespace(pid=int(pid)))
        yield probe, ui
        ui.close()
        assert process.wait(timeout=18) == 0
    finally:
        if process.poll() is None:
            process.kill()
            process.wait(timeout=6)


def account(probe, kind):
    result = probe.until(lambda: next((row[1:] for row in probe.rows('qa-account')
                                      if row[0] == kind), None), limit=40)
    assert result == ['signed_out', '0'], (kind, result)


def lifecycle(app, env, root, ordinary):
    library = root / 'NiconicoDesktopV'
    web = root / 'WebView2'
    run(app, env, '--qa-write')
    assert (web / 'EBWebView').is_dir()
    print('Synthetic .test marker stored by the dedicated WebView2 controller', flush=True)
    run(app.with_name('NiconicoDesktopV-LoginQA.exe'), env, '--gui-stream', success=False)
    with catalog(app, env, root) as (probe, ui):
        account(probe, 'startup')
        assert probe.rows('catalog-library-state')[-1][0] == '0'
        ui.button('settings')
        ui.button('signin')
        account(probe, 'preflight_sign_in')
        account(probe, 'sign_in')
        ui.button('recheck')
        account(probe, 'recheck')
        assert probe.rows('catalog-shell')[-1][2] == 'false'
        print('Catalog startup, preflight, persistent local document, return and explicit recheck passed',
              flush=True)
    run(app, env, '--qa-read')
    print('Separate process recovered the synthetic marker from the same QA folder', flush=True)
    with catalog(app, env, root) as (probe, ui):
        account(probe, 'startup')
        assert len(probe.rows('qa-account')) == 1
        assert probe.rows('catalog-shell')[-1][2] == 'false'
    # Use the real catalog -> player child path with a synthetic refusal.
    # Two scoped digests distinguish the QA store from the old decoy's one.
    rules = 'NiconicoDesktopV NG 1\n' + ''.join(f'{VIDEO_ID}/{s * 64}\n' for s in 'ab')
    (library / 'comment-ng-v1.txt').write_bytes(rules.encode('ascii'))
    with upstream({}, catalog=True, denied=True) as (port, requests, pairs):
        args = ('--watch-ui-fixture', str(port), '--gui-stream')
        with catalog(app, env, root, *args) as (probe, ui):
            ui.edit_query('synthetic')
            ui.click(*probe.rows('catalog-controls')[0][2:4])
            card = probe.until(lambda: next((r for r in probe.rows('catalog-card')
                                             if r[0] == VIDEO_ID), None))
            ui.button('save')
            probe.until(lambda: any(row[3] == '1' for row in probe.rows('catalog-shell')) or None)
            ui.click(*card[1:3])
            pid, = probe.until(lambda: next(iter(probe.rows('gui-child')), None))
            child = Probe(root / 'player.trace', probe.process)
            child.until(lambda: child.rows('service-watch-failure') or None)
            assert child.rows('qa-child-ng') == [['1', '2']]
            assert not pairs and 'guest' in requests
            hwnd = probe.until(lambda: ui.desktop.window(SimpleNamespace(pid=int(pid))))
            ui.desktop.post(hwnd, 0x0010)
            probe.until(lambda: probe.rows('gui-child-closed') or None)
        with catalog(app, env, root, *args) as (probe, ui):
            probe.until(lambda: any(row[3] == '1' for row in probe.rows('catalog-shell')) or None)
    doc = json.loads((library / 'library.json').read_text(encoding='utf-8'))
    assert len(doc['searches']) == 1 and not doc['bookmarks'] and not doc['history']
    assert (root / 'v_gui_feathericon.ttf').stat().st_size > 1024
    print('QA catalog saved and restored one search, child opened two QA rules, refusal wrote no history',
          flush=True)
    alias = web / 'alias'
    junction(alias, ordinary)
    run(app, env, '--qa-read', success=False)
    alias.rmdir()
    linked = library / 'linked'
    os.link(ordinary / 'NiconicoDesktopV' / 'library.json', linked)
    run(app, env, '--qa-read', success=False)
    linked.unlink()
    moved = root / 'moved'
    web.rename(moved)
    web.mkdir()
    run(app, env, '--qa-read', success=False)
    web.rmdir()
    moved.rename(web)
    run(app, env, '--qa-read')
    print('Nested junction, hard link and replaced UDF refused, valid identity accepted again', flush=True)


def kit_smoke(app, env, root):
    desk = Desktop()
    binary = app.with_name('NiconicoDesktopV-LoginQA.exe')
    for path in (app, binary):
        data = path.read_bytes()
        for marker in ('--qa-write', '--qa-read', '--watch-ui-fixture', 'NICO_WATCH_UI_TRACE',
                       '--official-login-check', 'v_profile_probe', 'NicoV-LoginQA-20261212-CI'):
            assert all(marker.encode(enc) not in data for enc in ('ascii', 'utf-16-le')), marker
    assert 'https://account.nicovideo.jp/login'.encode('utf-16-le') in binary.read_bytes()
    run(app, env, '--qa-write', success=False)
    for attempt in range(2):
        process = subprocess.Popen([app], cwd=app.parent, env=env)
        try:
            deadline = time.monotonic() + 40
            while process.poll() is None and time.monotonic() < deadline:
                query = (f'Get-CimInstance Win32_Process -Filter "ParentProcessId = {process.pid}" | '
                         'Where-Object {$_.Name -eq "NiconicoDesktopV-LoginQA.exe"} | '
                         'Select-Object -ExpandProperty ProcessId')
                pid = subprocess.check_output(['powershell.exe', '-NoProfile', '-Command', query],
                                              text=True, timeout=8).strip()
                if pid.isdecimal() and (hwnd := desk.window(SimpleNamespace(pid=int(pid)))):
                    title = ctypes.create_unicode_buffer(160)
                    desk.user.GetWindowTextW(hwnd, title, len(title))
                    if title.value == 'Niconico Desktop V - Login QA' and (root / 'WebView2/EBWebView').is_dir():
                        break
                time.sleep(.2)
            else:
                raise AssertionError(f'QA GUI startup failed, exit={process.poll()}')
            assert (root / 'NiconicoDesktopV/.library.lock').is_file()
            if attempt == 0:
                run(app, env, success=False)
            desk.post(hwnd, 0x0010)
            assert process.wait(timeout=15) == 0
            time.sleep(3)
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=6)
    print('Extracted manual kit opened twice, used dedicated library and UDF, refused concurrent launcher',
          flush=True)


def exercise(app, work, probe):
    local = local_data()
    root = local / ('NicoV-LoginQA-20261212-CI' if probe else 'NicoV-LoginQA-20261212')
    assert not os.path.lexists(root)
    env = dict(os.environ)
    ordinary, before, _ = decoys(work, env)
    env.pop('WEBVIEW2_USER_DATA_FOLDER')
    # Exclusive synthetic markers also cover the OS known folder, which the
    # WebView2 code resolves separately from the launcher's environment.
    sentinels = {}
    for name in ('NiconicoDesktopV', 'NiconicoDesktopV-WebView2', 'NiconicoDesktopV-Portable',
                 'NiconicoDesktopV-WebView2-Portable', 'NiconicoDesktopV-WebView2-PersistenceProbe'):
        path = local / name
        path.mkdir()
        (path / 'probe-marker').write_bytes(b'keep')
        sentinels[path] = snapshot(path)
    reject_bad_profiles(app, env, root, ordinary)
    if probe:
        lifecycle(app, env, root, ordinary)
    else:
        kit_smoke(app, env, root)
    assert snapshot(ordinary) == before
    for path, saved in sentinels.items():
        assert snapshot(path) == saved
    print('Known-folder and environment decoys unchanged', flush=True)


def main():
    parser = ArgumentParser()
    parser.add_argument('--probe', type=Path)
    parser.add_argument('--zip', type=Path)
    parser.add_argument('--commit')
    args = parser.parse_args()
    assert os.environ.get('GITHUB_ACTIONS') == 'true' and os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted'
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        if args.probe:
            exercise(args.probe, work, True)
        else:
            folder = work / 'Extracted Login QA'
            with ZipFile(args.zip) as archive:
                assert archive.testzip() is None
                archive.extractall(folder)
            assert (folder / 'BUILD.txt').read_text().splitlines()[0] == 'Source ' + args.commit
            for line in (folder / 'SHA256SUMS.txt').read_text(encoding='utf-8').splitlines():
                sha, name = line.split('  ', 1)
                assert digest(folder / name) == sha
            exercise(folder / 'Start-LoginQA.exe', work, False)


if __name__ == '__main__':
    main()
