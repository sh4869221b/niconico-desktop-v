"""Hosted-only offline QA. Exercise two kits on a brand-new synthetic CI store."""
from argparse import ArgumentParser
from collections import Counter
import os
from pathlib import Path
from stat import FILE_ATTRIBUTE_REPARSE_POINT, S_ISDIR
from types import SimpleNamespace
from threading import Event

from windows_login_qa import catalog, local_data, media, Probe, run, upstream, VIDEO_ID
from windows_watch_stream_gui import list_state, wait_for_child_close


# Emit only fixed labels, never raw names, targets, or paths.
CATEGORIES = {v.casefold() for v in (
    'Microsoft', 'Windows', 'INetCache', 'Content.IE5', 'Content.MSO', 'Content.Word',
    'Temporary Internet Files', 'History', 'History.IE5', 'Low', 'INetCookies', 'Cookies',
    'IE', 'Local Settings', 'AppData', 'Application Data', 'Local', 'Roaming', 'Temp',
    'fontconfig', 'NiconicoDesktopV', 'library.json', '.library.lock', 'comment-ng-v1.txt',
    'v_gui_feathericon.ttf', 'Media Foundation', 'Media Player', 'WebCache', 'Caches',
    'WindowsApps', 'D3DSCache', 'Packages', 'LocalCache', 'Code Cache', 'Cache',
    'Internet Explorer', 'DOMStore', 'VirtualStore', 'Fonts', 'MicrosoftEdge', 'Edge',
    'MSN', 'Documents', 'Start Menu', 'SendTo', 'Recent', 'Templates', 'NetHood',
    'PrintHood', 'My Documents', 'Music', 'Videos', 'Pictures', 'Saved Games',
)}


def inspect_synthetic(root, stage, live=False):
    # Report attributes only. Do not follow reparse points, resolve a target,
    # enter WebView2 or read file contents. This test never starts a browser.
    paths, ids = set(), set()
    counts = Counter()
    stack = [root]
    while stack:
        path = stack.pop()
        try:
            item = os.stat(path, follow_symlinks=False)
        except FileNotFoundError:
            if live:
                counts['transient'] += 1
                continue
            raise
        rel = path.relative_to(root)
        if item.st_file_attributes & FILE_ATTRIBUTE_REPARSE_POINT:
            labels = [v.casefold() if v.casefold() in CATEGORIES else 'other' for v in rel.parts]
            kind = 'dir' if item.st_file_attributes & 0x10 else 'file'
            print(f'Layout {stage} tag=0x{item.st_reparse_tag:08x} kind={kind} '
                  f'classes={"/".join(labels)}', flush=True)
            counts['reparse'] += 1
            continue
        if not live:
            key = item.st_dev, item.st_ino
            assert item.st_ino and key not in ids, 'duplicate item identity'
            ids.add(key)
            if not S_ISDIR(item.st_mode):
                assert item.st_nlink == 1
        paths.add(rel.as_posix())
        assert len(paths) <= 50000
        if S_ISDIR(item.st_mode):
            counts['directories'] += 1
            if rel.as_posix() != 'WebView2':
                stack.extend(path.iterdir())
        else:
            counts['files'] += 1
            if rel.as_posix().startswith('fontconfig/'):
                counts['fontconfig'] += 1
    assert {'LoginQA.lock', 'LoginQA.id', 'NiconicoDesktopV/.library.lock',
            'WebView2', 'v_gui_feathericon.ttf'} <= paths
    print(f'Layout {stage} counts={dict(counts)} '
          f'library={int("NiconicoDesktopV/library.json" in paths)} '
          f'ng={int("NiconicoDesktopV/comment-ng-v1.txt" in paths)}', flush=True)
    return counts['reparse']


def play(root, probe, ui, old, gate, requests):
    ui.edit_query('synthetic')
    ui.click(*probe.rows('catalog-controls')[0][2:4])
    card = probe.until(lambda: next((r for r in probe.rows('catalog-card') if r[0] == VIDEO_ID), None))
    if old:
        ui.button('save')
        probe.until(lambda: any(row[3] == '1' for row in probe.rows('catalog-shell')) or None)
    assert not inspect_synthetic(root, 'search-before-child', live=True)
    ui.click(*card[1:3])
    pid, = probe.until(lambda: next(iter(probe.rows('gui-child')), None))
    desk = ui.desktop
    hwnd = probe.until(lambda: desk.window(SimpleNamespace(pid=int(pid))))
    desk.user.SetForegroundWindow(hwnd)
    player = Probe(root / 'player.trace', probe.process)
    player.until(lambda: player.rows('qa-child-ng') == [['1', '0']] or None)
    controls = player.until(lambda: next(iter(player.rows('service-gui-controls')), None))
    px, py, qx, qy, rx, ry, rw = map(int, controls[:7])
    probe.until(lambda: 'guest' in requests or None)
    inspect_synthetic(root, 'child-before-response', live=True)
    gate.set()
    player.until(lambda: player.clock(lambda t, paused, seeking, ended: t > .55 and not paused))
    player.until(lambda: player.rows('mf-overlay') or None)
    probe.until(lambda: probe.rows('catalog-history-recorded') == [['1']] or None)
    desk.click(hwnd, px, py)
    player.until(lambda: player.clock(lambda t, paused, seeking, ended: paused and not ended))
    inspect_synthetic(root, 'after-play-before-ng-or-quality', live=True)
    if old:
        desk.click(hwnd, *map(int, controls[-2:]))
        player.until(lambda: row if (row := list_state(player)) and row[0] == 0 and row[1] >= 0 else None)
        ng = player.until(lambda: next((r for r in reversed(player.rows('mf-ng'))
                                        if r[:4] == ['0', '0', '-1', '60']), None))
        desk.click(hwnd, *map(int, ng[8:10]))
        player.until(lambda: any(r[:4] == ['0', '1', '-1', '40'] for r in player.rows('mf-ng')) or None)
    else:
        desk.click(hwnd, rx + rw // 2, ry)
        seek = player.until(lambda: player.clock(lambda t, paused, seeking, ended:
                                                 paused and not seeking and 3.6 <= t <= 4.5))
        clocks = len(player.rows('mf-clock'))
        desk.click(hwnd, qx, qy)
        player.until(lambda: len(player.rows('service-open')) == 2 or None)
        player.until(lambda: len(player.rows('mf-clock')) > clocks or None)
        restored = player.until(lambda: player.clock(lambda t, paused, seeking, ended:
                                                     paused and not seeking and abs(t - seek) < .35))
        desk.click(hwnd, px, py)
        player.until(lambda: player.clock(lambda t, paused, seeking, ended:
                                         not paused and not seeking and t > seek + .4))
        print(f'Layout seek={seek:.3f} quality_restored={restored:.3f} resumed=1', flush=True)
    inspect_synthetic(root, 'after-ng-or-quality', live=True)
    desk.post(hwnd, 0x0010)
    wait_for_child_close(probe, 1, 1 if old else 2)
    assert probe.rows('catalog-history-recorded') == [['1']]


def main():
    parser = ArgumentParser()
    parser.add_argument('--encoder', type=Path, required=True)
    parser.add_argument('--kit', choices=['old', 'new'], required=True)
    args = parser.parse_args()
    if not (__debug__ and os.environ.get('GITHUB_ACTIONS') == 'true' and
            os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted' and os.name == 'nt'):
        raise SystemExit('Requires an ephemeral GitHub-hosted Windows runner')
    root = local_data() / 'NicoV-LoginQA-20261212-CI'
    if os.path.lexists(root):
        raise SystemExit('CI store already exists')
    env = dict(os.environ)
    assert 'NICO_LOGIN_QA_SIGNED_FIXTURE' not in env
    work = Path(env['RUNNER_TEMP'])
    generated = work / 'layout-media'
    generated.mkdir()
    files = media(args.encoder, generated)
    launcher = work / (args.kit + '-kit') / 'Start-LoginQA.exe'
    gate = Event()
    with upstream(files, catalog=True, watch_gate=gate) as (port, requests, pairs):
        params = ('--watch-ui-fixture', str(port), '--gui-stream')
        with catalog(launcher, env, root, *params) as (probe, ui):
            probe.until(lambda: probe.rows('catalog-shell') or None)
            assert not probe.rows('qa-account')
        assert not inspect_synthetic(root, 'cold-exit')
        try:
            with catalog(launcher, env, root, *params) as (probe, ui):
                play(root, probe, ui, args.kit == 'old', gate, requests)
                assert not probe.rows('qa-account')
        finally:
            gate.set()
        assert len(pairs) == requests.count('guest') == (1 if args.kit == 'old' else 2)
        assert not {'account', 'signed-watch', 'wrong-watch-route'}.intersection(requests)
        print(f'Layout {args.kit} player and launcher exit=0, guest={len(pairs)} account=0', flush=True)
        assert inspect_synthetic(root, 'post-play-exit') > 0, 'reparse not reproduced'
        run(launcher, env, *params, expected=1, guard='operation=3 web=0 win32=0')
        print('Layout reproduced the exact pre-catalog refusal on synthetic restart', flush=True)


if __name__ == '__main__':
    main()
