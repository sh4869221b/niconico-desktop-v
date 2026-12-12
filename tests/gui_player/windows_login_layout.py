"""Hosted-only offline QA. Exercise two kits on a brand-new synthetic CI store."""
from argparse import ArgumentParser
from collections import Counter
import os
from pathlib import Path
from stat import FILE_ATTRIBUTE_REPARSE_POINT, S_ISDIR
from types import SimpleNamespace

from windows_login_qa import catalog, local_data, media, Probe, upstream, VIDEO_ID
from windows_watch_stream_gui import list_state, wait_for_child_close


def inspect_synthetic(root, stage, written):
    # Aggregate only metadata, after the launcher has exited. Do not follow
    # reparse points or enter WebView2. This test never starts a browser.
    paths, ids = set(), set()
    counts = Counter()
    stack = [root]
    while stack:
        path = stack.pop()
        item = os.stat(path, follow_symlinks=False)
        assert not item.st_file_attributes & FILE_ATTRIBUTE_REPARSE_POINT, 'reparse attribute'
        key = item.st_dev, item.st_ino
        assert item.st_ino and key not in ids, 'duplicate item identity'
        ids.add(key)
        assert len(ids) <= 50000
        rel = path.relative_to(root).as_posix()
        paths.add(rel)
        if S_ISDIR(item.st_mode):
            counts['directories'] += 1
            if rel != 'WebView2':
                stack.extend(path.iterdir())
        else:
            assert item.st_nlink == 1
            counts['files'] += 1
            if rel.startswith('fontconfig/'):
                counts['fontconfig'] += 1
    assert {'LoginQA.lock', 'LoginQA.id', 'NiconicoDesktopV/.library.lock',
            'WebView2', 'v_gui_feathericon.ttf'} <= paths
    assert ('NiconicoDesktopV/library.json' in paths) == written
    assert ('NiconicoDesktopV/comment-ng-v1.txt' in paths) == written
    print(f'Layout {stage} dirs={counts["directories"]} files={counts["files"]} '
          f'fontconfig_files={counts["fontconfig"]} icon=1 library_and_ng={int(written)} '
          'reparse=0 duplicate_ids=0 multilink_files=0 launcher_exit=0', flush=True)


def play(root, probe, ui, old):
    ui.edit_query('synthetic')
    ui.click(*probe.rows('catalog-controls')[0][2:4])
    card = probe.until(lambda: next((r for r in probe.rows('catalog-card') if r[0] == VIDEO_ID), None))
    if old:
        ui.button('save')
        probe.until(lambda: any(row[3] == '1' for row in probe.rows('catalog-shell')) or None)
    ui.click(*card[1:3])
    pid, = probe.until(lambda: next(iter(probe.rows('gui-child')), None))
    desk = ui.desktop
    hwnd = probe.until(lambda: desk.window(SimpleNamespace(pid=int(pid))))
    desk.user.SetForegroundWindow(hwnd)
    player = Probe(root / 'player.trace', probe.process)
    # Distinct from the previous trace. Only the second player loads an NG rule.
    player.until(lambda: player.rows('qa-child-ng') == [['1', '0' if old else '1']] or None)
    controls = player.until(lambda: next(iter(player.rows('service-gui-controls')), None))
    px, py, qx, qy, rx, ry, rw = map(int, controls[:7])
    player.until(lambda: player.clock(lambda t, paused, seeking, ended: t > .55 and not paused))
    player.until(lambda: player.rows('mf-overlay') or None)
    probe.until(lambda: probe.rows('catalog-history-recorded') == [['1']] or None)
    desk.click(hwnd, px, py)
    player.until(lambda: player.clock(lambda t, paused, seeking, ended: paused and not ended))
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
    desk.post(hwnd, 0x0010)
    wait_for_child_close(probe, 1, 1 if old else 2)
    assert probe.rows('catalog-history-recorded') == [['1']]


def main():
    parser = ArgumentParser()
    parser.add_argument('--encoder', type=Path, required=True)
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
    for stage in ['old-cold', 'old-save', 'old-reopen', 'new-reopen', 'new-quality',
                  'new-after-quality', 'new-repeat']:
        kit, action = stage.split('-', 1)
        launcher = work / (kit + '-kit') / 'Start-LoginQA.exe'
        with upstream(files, catalog=True) as (port, requests, pairs):
            with catalog(launcher, env, root, '--watch-ui-fixture', str(port), '--gui-stream') as (probe, ui):
                shell = probe.until(lambda: next(iter(probe.rows('catalog-shell')), None))
                assert shell[2:4] == ['false', '0' if stage in ('old-cold', 'old-save') else '1']
                if action in ('save', 'quality'):
                    play(root, probe, ui, kit == 'old')
                assert not probe.rows('qa-account')
            count = {'save': 1, 'quality': 2}.get(action, 0)
            assert len(pairs) == requests.count('guest') == count
            assert not {'account', 'signed-watch', 'wrong-watch-route'}.intersection(requests)
        inspect_synthetic(root, stage, stage != 'old-cold')
    print('Layout 7 launches, saved search and NG restored, 2 history events, '
          '3 guest opens, 0 account actions', flush=True)


if __name__ == '__main__':
    main()
