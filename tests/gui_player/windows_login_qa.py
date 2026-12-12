"""Hosted Windows only. Synthetic app-owned state, no account or user input."""

from argparse import ArgumentParser
from contextlib import contextmanager
import ctypes
from ctypes import wintypes as w
import json
import os
import re
import stat
from pathlib import Path
import subprocess
import tempfile
import time
from types import SimpleNamespace
from zipfile import ZipFile

from catalog_shell import Controls
from windows_gui_zip import digest
from windows_mf_gui import Probe
from windows_presentation import Desktop
from windows_visitor import decoys, snapshot
from windows_visitor_composition import (GCS_COMPSTR, WM_IME_COMPOSITION,
                                         WM_IME_STARTCOMPOSITION, exercise as exercise_ime, ink)
from windows_watch_gui import CUE_TIMES, VIDEO_ID, media, upstream
from windows_watch_stream_gui import wait_for_child_close

FEATHERICON_SHA = 'd232ac9f45d4116c532fae628993f48bd63df2317215e9332f049c59f39d87c7'
NOTICE_SHA = '28d055822742fc96b860d1218040f9a276f1b159acb54d43785b63f150b9efdc'


def local_data():
    folder = ctypes.create_unicode_buffer(260)
    assert ctypes.windll.shell32.SHGetFolderPathW(None, 0x1c, None, 0, folder) == 0
    return Path(folder.value)


def run(app, env, *args, expected=0, guard=None):
    result = subprocess.run([app, *args], cwd=app.parent, env=env, timeout=45,
                            stderr=subprocess.PIPE if guard else None)
    if guard:
        message = f'Login QA [13] {guard}'
        assert message.encode('ascii') in result.stderr, 'Unexpected guard classification'
        print(message, flush=True)
    assert result.returncode == expected, (args[:1], result.returncode)


def junction(path, target):
    subprocess.run(['cmd.exe', '/d', '/c', 'mklink', '/J', path, target],
                   stdout=subprocess.DEVNULL, check=True, timeout=10)


def reject_bad_profiles(app, env, root, ordinary):
    run(app, dict(env, WEBVIEW2_USER_DATA_FOLDER=str(ordinary)), expected=1)
    run(app, env, '--portable', expected=1)
    junction(root, ordinary)
    run(app, env, expected=1)
    root.rmdir()
    root.mkdir()
    run(app, env, expected=1)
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


def start_inline_preview(probe, ui):
    # Local document build only. Do not submit a search in this window.
    ui.edit_query('合成')
    x, y = map(int, probe.rows('catalog-controls')[0][:2])

    def sample():
        return ink(ui.desktop, ui.window, x - 295, y)

    probe.until(lambda: len(sample()) < 8 or None)
    baseline = sample()
    ui.desktop.post(ui.window, WM_IME_STARTCOMPOSITION)
    ui.desktop.post(ui.window, WM_IME_COMPOSITION, 0xE001, GCS_COMPSTR | 0x80)
    probe.until(lambda: len({px for px, _ in sample() - baseline}) >= 22 or None)
    return sample


def lifecycle(app, env, root, ordinary, replacement):
    library = root / 'NiconicoDesktopV'
    web = root / 'WebView2'
    started = time.monotonic()
    run(app, env, '--qa-write')
    print(f'Cold synthetic WebView2 cycle_ms={round(1000 * (time.monotonic() - started))}', flush=True)
    assert (web / 'EBWebView').is_dir()
    print('Synthetic .test marker stored by the dedicated WebView2 controller', flush=True)
    run(app.with_name('NiconicoDesktopV-LoginQA.exe'), env, '--gui-stream', expected=12)
    with catalog(app, env, root) as (probe, ui):
        account(probe, 'startup')
        assert probe.rows('catalog-library-state')[-1][0] == '0'
        probe.until(lambda: ui.desktop.user.GetForegroundWindow() == ui.window or None)
        sample = start_inline_preview(probe, ui)
        ui.button('settings')
        ui.button('signin')
        account(probe, 'preflight_sign_in')
        account(probe, 'sign_in')
        ui.button('recheck')
        account(probe, 'recheck')
        assert probe.rows('catalog-shell')[-1][2] == 'false'
        ui.desktop.user.SetForegroundWindow(ui.window)
        probe.until(lambda: ui.desktop.user.GetForegroundWindow() == ui.window or None)
        ui.key('Escape')
        probe.until(lambda: probe.rows('catalog-shell')[-1][0] == 'search' or None)
        probe.until(lambda: len(sample()) < 8 or None)
        assert not probe.rows('catalog-request')
        print('Inline preview cleared on settings entry and absent after local WebView2 return; zero searches',
              flush=True)
        print('Catalog startup, preflight, persistent local document, return and explicit recheck passed',
              flush=True)
    run(app, env, '--qa-read')
    # Only the software is extracted twice. The guarded, immutable directory
    # identifiers and synthetic WebView2 marker must survive the change of path.
    identity = digest(root / 'LoginQA.id')
    assert not replacement.samefile(app)
    run(replacement, env, '--qa-read')
    assert digest(root / 'LoginQA.id') == identity
    print('Second offline ZIP extraction reused the same profile identity and synthetic marker',
          flush=True)
    with upstream({}, catalog=True) as (port, requests, pairs):
        with catalog(replacement, env, root, '--watch-ui-fixture', str(port), '--gui-stream') as (probe, ui):
            probe.until(lambda: ui.desktop.user.GetForegroundWindow() == ui.window or None)
            exercise_ime('inline-geometry', ui.desktop, ui.window, probe, requests)
            assert not pairs and requests.count('search') == 2
            print('Reopened LoginQA: off-origin IME commit, two ordinary Enter searches, two exact responses',
                  flush=True)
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
            wait_for_child_close(probe, 1, 1)
        with catalog(app, env, root, *args) as (probe, ui):
            probe.until(lambda: any(row[3] == '1' for row in probe.rows('catalog-shell')) or None)
    doc = json.loads((library / 'library.json').read_text(encoding='utf-8'))
    assert len(doc['searches']) == 1 and not doc['bookmarks'] and not doc['history']
    print('QA catalog saved and restored one search, child opened two QA rules, refusal wrote no history',
          flush=True)
    with (root / 'LoginQA.lock').open('rb'):
        run(app, env, '--qa-read', expected=1, guard='operation=10 web=0 win32=32')
    run(app, env, '--qa-read')
    print('Dedicated lock held then released, refused then reopened', flush=True)
    alias = web / 'alias'
    junction(alias, ordinary)
    run(app, env, '--qa-read', expected=1, guard='operation=3 web=1 win32=0')
    alias.rmdir()
    linked = library / 'linked'
    os.link(ordinary / 'NiconicoDesktopV' / 'library.json', linked)
    run(app, env, '--qa-read', expected=1, guard='operation=7 web=0 win32=0')
    linked.unlink()
    moved = root / 'moved'
    web.rename(moved)
    web.mkdir()
    run(app, env, '--qa-read', expected=1)
    web.rmdir()
    moved.rename(web)
    run(app, env, '--qa-read')
    print('Nested junction, hard link and replaced UDF refused, valid identity accepted again', flush=True)


def scratch_dirs(local):
    # Called only on a fresh hosted Windows runner. No previous CI runs.
    return {p for p in local.glob('NicoV-QA-MF2-CI-*')
            if re.fullmatch('NicoV-QA-MF2-CI-[a-f0-9]{32}', p.name)}


def check_layout(root, scratch):
    # Inspect only attributes under the synthetic stores, never a link target.
    # The full startup guard separately checks the browser subtree.
    hits = []
    for base in (root, scratch):
        todo = [base]
        while todo:
            path = todo.pop()
            info = path.stat(follow_symlinks=False)
            rel = path.relative_to(base).as_posix().lower()
            if info.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
                assert base == scratch
                hits.append((rel, info.st_reparse_tag))
            elif stat.S_ISDIR(info.st_mode):
                if base == scratch:
                    assert rel not in ('webview2', 'niconicodesktopv')
                if rel != 'webview2':
                    todo.extend(path.iterdir())
    assert hits == [('appdata/local/microsoft/windows/inetcache/content.ie5', 0xa0000003)]
    print('Layout persistent reparse=0, fresh MF scratch Content.IE5=1, no scratch library or UDF',
          flush=True)


def signed_playback(app, env, root, files, restart):
    # Only the fresh hosted CI store created by exercise() contains this fixture.
    assert root.name == 'NicoV-LoginQA-v2-20261212-CI'
    store = root / 'NiconicoDesktopV' / 'library.json'
    before = json.loads(store.read_text(encoding='utf-8'))
    assert len(before['searches']) == 1 and len(before['history']) == int(restart)
    previous = scratch_dirs(root.parent)
    trace = root / 'player.trace'
    trace.unlink(missing_ok=True)
    synthetic = dict(env, NICO_LOGIN_QA_SIGNED_FIXTURE='1')
    with upstream(files, signed=True, catalog=True, account_code=200) as (port, requests, pairs):
        args = ('--watch-ui-fixture', str(port), '--gui-stream')
        with catalog(app, synthetic, root, *args) as (probe, ui):
            probe.until(lambda: ['startup', 'signed_in', '0'] in probe.rows('qa-account') or None)
            assert requests == ['account'] and json.loads(store.read_text(encoding='utf-8')) == before
            ui.edit_query('synthetic')
            ui.click(*probe.rows('catalog-controls')[0][2:4])
            card = probe.until(lambda: next((r for r in probe.rows('catalog-card')
                                             if r[0] == VIDEO_ID), None))
            ui.click(*card[1:3])
            pid, = probe.until(lambda: next(iter(probe.rows('gui-child')), None))
            desk = ui.desktop
            hwnd = probe.until(lambda: desk.window(SimpleNamespace(pid=int(pid))))
            desk.user.SetForegroundWindow(hwnd)
            child = Probe(trace, probe.process)
            controls = child.until(lambda: next(iter(child.rows('service-gui-controls')), None))
            px, py, qx, qy, rx, ry, rw = map(int, controls[:7])
            child.until(lambda: child.clock(lambda t, paused, seeking, ended: t > .55 and not paused))
            child.until(lambda: child.rows('mf-overlay') or None)
            probe.until(lambda: probe.rows('catalog-history-recorded') == [['1']] or None)
            first = json.loads(store.read_text(encoding='utf-8'))
            assert len(first['history']) == 1 and first['history'][0]['video_id'] == VIDEO_ID
            assert first['history'][0]['watched_at_ms'] > 0
            if restart:
                assert before['history'][0]['video_id'] == VIDEO_ID
                assert first['history'][0]['watched_at_ms'] > before['history'][0]['watched_at_ms']
            assert child.rows('qa-child-ng') == [['1', '2']]
            fresh, = scratch_dirs(root.parent) - previous
            info = fresh.stat(follow_symlinks=False)
            assert stat.S_ISDIR(info.st_mode) and not info.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT
            assert first['searches'] == before['searches']
            desk.click(hwnd, px, py)
            child.until(lambda: child.clock(lambda t, paused, seeking, ended: paused and not ended))
            desk.click(hwnd, rx + rw // 2, ry)
            seek = child.until(lambda: child.clock(lambda t, paused, seeking, ended:
                                                   paused and not seeking and 3.6 <= t <= 4.5))
            assert json.loads(store.read_text(encoding='utf-8')) == first
            clock_count = len(child.rows('mf-clock'))
            desk.click(hwnd, qx, qy)
            child.until(lambda: len(child.rows('service-open')) == 2 or None)
            child.until(lambda: child.rows('service-comments') == [[str(len(CUE_TIMES))]] * 2 or None)
            child.until(lambda: len(child.rows('mf-clock')) > clock_count or None)
            restored = child.until(lambda: child.clock(lambda t, paused, seeking, ended:
                                                       paused and not seeking and abs(t - seek) < .35))
            desk.click(hwnd, px, py)
            resumed = child.until(lambda: child.clock(lambda t, paused, seeking, ended:
                                                      not paused and not seeking and t > seek + .4))
            assert any(row[2] == '1' for row in child.rows('mf-frame'))
            assert requests.count('account') == 1 and requests.count('signed-watch') == 2
            assert 'guest' not in requests and 'wrong-watch-route' not in requests
            assert pairs == [[['v-low', 'a'], ['v-high', 'a']], [['v-low', 'a']]]
            desk.post(hwnd, 0x0010)
            wait_for_child_close(probe, 1, 2)
            assert probe.rows('catalog-history-recorded') == [['1']]
        assert json.loads(store.read_text(encoding='utf-8')) == first
        assert scratch_dirs(root.parent) == previous | {fresh}
        check_layout(root, fresh)
        print(f'Loopback signed_in: restarted={int(restart)}, startup new visits=0, first frame=1, seek={seek:.3f}, '
              f'quality restored={restored:.3f}, resumed={resumed:.3f}, signed requests=2, '
              'guest=0, history and saved search preserved, launcher exit=0', flush=True)


def kit_window(desk, binary):
    # Only the isolated catalog from this exact extracted directory is ours.
    # Check the actual window owner without starting PowerShell or WMI.
    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    desk.user.FindWindowW.argtypes = [w.LPCWSTR, w.LPCWSTR]
    desk.user.FindWindowW.restype = w.HWND
    kernel.OpenProcess.argtypes = [w.DWORD, w.BOOL, w.DWORD]
    kernel.OpenProcess.restype = w.HANDLE
    kernel.QueryFullProcessImageNameW.argtypes = [w.HANDLE, w.DWORD, w.LPWSTR, ctypes.POINTER(w.DWORD)]
    kernel.QueryFullProcessImageNameW.restype = w.BOOL
    kernel.CloseHandle.argtypes = [w.HANDLE]
    kernel.CloseHandle.restype = w.BOOL
    hwnd = desk.user.FindWindowW(None, 'Niconico Desktop V - Login QA')
    if not hwnd or not desk.user.IsWindowVisible(hwnd):
        return None
    pid = w.DWORD()
    assert desk.user.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    handle = kernel.OpenProcess(0x1000, False, pid.value)  # PROCESS_QUERY_LIMITED_INFORMATION
    assert handle
    try:
        path = ctypes.create_unicode_buffer(32768)
        size = w.DWORD(len(path))
        assert kernel.QueryFullProcessImageNameW(handle, 0, path, ctypes.byref(size))
        assert binary.samefile(path.value)
        return hwnd
    finally:
        kernel.CloseHandle(handle)


def startup_window(desk, catalog):
    # The startup session check owns this hidden window until its callback.
    # Inspect window ownership only. No document or account data is read.
    hidden = desk.user.FindWindowW('NicoVOfficialLogin', None)
    if not hidden:
        return False
    owner, other = w.DWORD(), w.DWORD()
    assert desk.user.GetWindowThreadProcessId(catalog, ctypes.byref(owner))
    return bool(desk.user.GetWindowThreadProcessId(hidden, ctypes.byref(other))
                and owner.value == other.value)


def kit_smoke(app, env, root):
    desk = Desktop()
    binary = app.with_name('NiconicoDesktopV-LoginQA.exe')
    for path in (app, binary):
        data = path.read_bytes()
        for marker in ('--qa-write', '--qa-read', '--watch-ui-fixture', 'NICO_WATCH_UI_TRACE',
                       '--official-login-check', 'v_profile_probe', 'NicoV-LoginQA-v2-20261212-CI',
                       'NICO_WATCH_SYNTHETIC_SESSION', 'NICO_CATALOG_TEST_ACCOUNT',
                       'NICO_LOGIN_QA_SIGNED_FIXTURE', 'synthetic-watch-session'):
            assert all(marker.encode(enc) not in data for enc in ('ascii', 'utf-16-le')), marker
    assert 'https://account.nicovideo.jp/login'.encode('utf-16-le') in binary.read_bytes()
    for symbol in (b'ImmGetCompositionStringW', b'ImmSetCandidateWindow', b'SetWindowSubclass'):
        assert symbol in binary.read_bytes(), symbol
    assert b'GetWindowSubclass' not in binary.read_bytes()
    print('Manual GUI imports the inline IME functions, with no v6-only subclass lookup', flush=True)
    run(app, env, '--qa-write', expected=1)
    original = set(app.parent.rglob('*'))
    # Keep the original pair, including the 3 s relaunch interval. Compare
    # immediate and settled closes on the same uncredentialed QA profile.
    previous_exit = None
    # Four relaunches in each group. Never retry or suppress a failed open.
    schedule = [(0, 3), (2, 0), (0, 0)] * 4 + [(2, 0)]
    for attempt, (hold, gap) in enumerate(schedule):
        started = time.monotonic()
        interval = -1 if previous_exit is None else round(1000 * (started - previous_exit))
        print(f'QA launch={attempt + 1} gap_ms={interval}', flush=True)
        process = subprocess.Popen([app], cwd=app.parent, env=env)
        try:
            deadline = time.monotonic() + 40
            while process.poll() is None and time.monotonic() < deadline:
                hwnd = kit_window(desk, binary)
                if hwnd and (root / 'WebView2/EBWebView').is_dir():
                    break
                time.sleep(.2)
            else:
                raise AssertionError(f'QA GUI startup failed, exit={process.poll()}')
            assert (root / 'NiconicoDesktopV/.library.lock').is_file()
            if attempt == 0:
                print('Concurrent launch during the first catalog, refusal required', flush=True)
                run(app, env, expected=1)
            if hold:
                time.sleep(hold)
            pending = startup_window(desk, hwnd)
            closing = time.monotonic()
            desk.post(hwnd, 0x0010)
            status = process.wait(timeout=15)
            previous_exit = time.monotonic()
            print(f'QA close={attempt + 1} hold_s={hold} startup_window={int(pending)} '
                  f'open_ms={round(1000 * (closing - started))} '
                  f'close_ms={round(1000 * (previous_exit - closing))} exit={status}', flush=True)
            assert status == 0
            time.sleep(gap)
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=6)
    assert set(app.parent.rglob('*')) == original, 'Unexpected file in the extracted kit'
    print(f'Extracted manual kit completed {len(schedule)} launches, used dedicated library and UDF, '
          'refused concurrent launcher',
          flush=True)


def exercise(app, work, probe, replacement=None, encoder=None):
    local = local_data()
    root = local / ('NicoV-LoginQA-v2-20261212-CI' if probe else 'NicoV-LoginQA-v2-20261212')
    assert not os.path.lexists(root) and not scratch_dirs(local)
    env = dict(os.environ)
    ordinary, before, _ = decoys(work, env)
    env.pop('WEBVIEW2_USER_DATA_FOLDER')
    # Exclusive synthetic markers also cover the OS known folder, which the
    # WebView2 code resolves separately from the launcher's environment.
    sentinels = {}
    for name in ('NicoV-LoginQA-20261212', 'NicoV-LoginQA-20261212-CI',
                 'NicoV-LoginQA-v2-20261212' if probe else 'NicoV-LoginQA-v2-20261212-CI',
                 'NiconicoDesktopV', 'NiconicoDesktopV-WebView2', 'NiconicoDesktopV-Portable',
                 'NiconicoDesktopV-WebView2-Portable', 'NiconicoDesktopV-WebView2-PersistenceProbe'):
        path = local / name
        path.mkdir()
        (path / 'probe-marker').write_bytes(b'keep')
        sentinels[path] = snapshot(path)
    reject_bad_profiles(app, env, root, ordinary)
    if probe:
        lifecycle(app, env, root, ordinary, replacement)
        generated = work / 'local-media'
        generated.mkdir()
        files = media(encoder, generated)
        identity = digest(root / 'LoginQA.id')
        for restart, launcher in enumerate((replacement, app)):
            signed_playback(launcher, env, root, files, bool(restart))
            # Separate local-only WebView2 marker. The service fixture supplies
            # signed_in independently, never by reading a real user session.
            run(launcher, env, '--qa-read')
            assert digest(root / 'LoginQA.id') == identity
            print(f'Post-play restart {restart + 1}: guarded WebView2 test marker recovered, same identity',
                  flush=True)
    else:
        kit_smoke(app, env, root)
    assert digest(root / 'v_gui_feathericon.ttf') == FEATHERICON_SHA
    print(f'Embedded Feathericon extracted by the GUI SHA-256 {FEATHERICON_SHA}', flush=True)
    assert snapshot(ordinary) == before
    for path, saved in sentinels.items():
        assert snapshot(path) == saved
    print('Known-folder, v1, other variant and environment decoys unchanged', flush=True)


def main():
    parser = ArgumentParser()
    parser.add_argument('--probe', type=Path)
    parser.add_argument('--encoder', type=Path)
    parser.add_argument('--zip', type=Path)
    parser.add_argument('--commit')
    args = parser.parse_args()
    if not (__debug__ and os.environ.get('GITHUB_ACTIONS') == 'true'
            and os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted' and os.name == 'nt'):
        raise SystemExit('Requires a fresh hosted Windows runner')
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        if args.probe:
            replacement = work / 'Second offline kit'
            with ZipFile(args.zip) as archive:
                assert archive.testzip() is None
                assert archive.read('BUILD.txt').decode().splitlines()[0] == 'Source ' + args.commit
                archive.extractall(replacement)
            assert args.encoder and args.encoder.is_file()
            exercise(args.probe, work, True, replacement / 'Start-LoginQA.exe', args.encoder)
        else:
            folder = work / 'Extracted Login QA'
            with ZipFile(args.zip) as archive:
                assert archive.testzip() is None
                archive.extractall(folder)
            build = (folder / 'BUILD.txt').read_text(encoding='utf-8').splitlines()
            assert build[0] == 'Source ' + args.commit
            assert 'Start-LoginQA.exe -> NiconicoDesktopV-LoginQA.exe' in build
            assert ('Feathericon https://github.com/feathericon/feathericon/blob/'
                    'c60fd50debdce9fc6bfda37eda2d7c812e769d03/build/fonts/feathericon.ttf') in build
            assert f'Feathericon SHA-256 {FEATHERICON_SHA} (licenses/Feathericon-MIT.txt)' in build
            assert digest(folder / 'licenses/Feathericon-MIT.txt') == NOTICE_SHA
            print(f'Feathericon MIT notice in extracted ZIP SHA-256 {NOTICE_SHA}', flush=True)
            manifest = folder / 'SHA256SUMS.txt'
            payload = {path.relative_to(folder).as_posix() for path in folder.rglob('*')
                       if path.is_file() and path != manifest}
            for line in manifest.read_text(encoding='utf-8').splitlines():
                sha, name = line.split('  ', 1)
                assert name in payload and digest(folder / name) == sha
                payload.remove(name)
            assert not payload
            for name in ('Start-LoginQA.exe', 'NiconicoDesktopV-LoginQA.exe'):
                print(f'{name} SHA-256 {digest(folder / name)}', flush=True)
            print(f'LoginQA ZIP SHA-256 {digest(args.zip)}', flush=True)
            print(f'Manifest SHA-256 {digest(manifest)} (all payload files verified)', flush=True)
            exercise(folder / 'Start-LoginQA.exe', work, False)


if __name__ == '__main__':
    main()
