"""Exercise the opt-in D3D11 vlang/gui player through the ordinary catalog."""

from argparse import ArgumentParser
import json
import os
from pathlib import Path
import subprocess
from threading import Event
from types import SimpleNamespace

from windows_mf_gui import Probe, check_fullscreen, choose_speed, region_colors
from windows_presentation import Desktop
from windows_visitor import decoys, verify_decoys
from windows_watch_gui import CUE_TIMES, SECOND_VIDEO, VIDEO_ID, media, upstream, wheel_down


def has_rows(probe, label, count):
    return True if len(probe.rows(label)) >= count else None


def key(desktop, hwnd, virtual, scan):
    value = (scan << 16) | 1
    desktop.post(hwnd, 0x0100, virtual, value)
    desktop.post(hwnd, 0x0101, virtual, 0xc0000000 | value)


def list_state(probe):
    rows = probe.rows('service-gui-list')
    if rows:
        follow, row, offset = rows[-1]
        return int(follow), int(row), float(offset)
    return None


def assert_history_after_restart(command, env, work, desk, expected):
    trace = work / 'catalog-restarted.trace'
    process = subprocess.Popen(command, env=dict(env, NICO_WATCH_UI_TRACE=str(trace)))
    hwnd = None
    try:
        probe = Probe(trace, process)
        hwnd = probe.until(lambda: desk.window(process) or None)
        desk.user.SetForegroundWindow(hwnd)
        controls = probe.until(lambda: next(iter(probe.rows('catalog-controls')), None))
        qx, qy, sx, sy = map(int, controls[:4])
        desk.click(hwnd, qx, qy)
        for ch in 'synthetic':
            desk.post(hwnd, 0x0102, ord(ch), 1)
        desk.click(hwnd, sx, sy)
        card = probe.until(lambda: next((row for row in probe.rows('catalog-card')
                                         if row[0] == VIDEO_ID), None))
        desk.click(hwnd, *map(int, card[3:5]))
        probe.until(lambda: any(row[:2] == [VIDEO_ID, '前回視聴']
                                for row in probe.rows('catalog-library-video')) or None)
        assert not probe.rows('catalog-history-recorded')
        assert read_history(work) == expected
    finally:
        if hwnd and process.poll() is None:
            desk.post(hwnd, 0x0010)
        try:
            assert process.wait(timeout=8) == 0
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=6)
            raise


def read_history(work):
    path = work / 'niconico-desktop-v-fixture' / 'library.json'
    return json.loads(path.read_text(encoding='utf-8'))['history'] if path.exists() else []


def exercise(app, font, work, port, requests, pairs, denied=False, signed=False, visitor=False,
             watch_gate=None, restart_library=None, watch_error=None, startup=None):
    catalog_trace, player_trace = work / 'catalog.trace', work / 'player.trace'
    env = dict(os.environ, NICONICO_UI_FONT=str(font), NICO_WATCH_UI_TRACE=str(catalog_trace),
               NICONICO_FIXTURE_LIBRARY_DIR=str(work.resolve()),
               NICO_GUI_WATCH_TRACE=str(player_trace))
    check_volume = os.environ.get('CHECK_MF_START_VOLUME') == '1' and not signed and not denied
    if check_volume:
        from windows_mf_volume import levels
        native = work / 'native-volume.trace'
        env['NICO_MF_VOLUME_TRACE'] = str(native)
    if not visitor:
        env['NICO_CATALOG_TEST_ACCOUNT'] = '1'
    if signed:
        env['NICO_WATCH_SYNTHETIC_SESSION'] = '1'
    if restart_library:
        env['NICONICO_FIXTURE_LIBRARY_DIR'] = str(restart_library.resolve())
        prior = read_history(restart_library)
        assert len(prior) == 1
    command = [app, '--watch-ui-fixture', str(port), '--gui-stream']
    if visitor:
        state = decoys(work, env, VIDEO_ID)
        command.append('--visitor')
    desk = Desktop()
    catalog_log = work / 'catalog.log'
    with catalog_log.open('wb') as output:
        process = subprocess.Popen(command, env=env,
                                   stdout=output, stderr=subprocess.STDOUT)
    if startup:
        startup.launcher = process
    catalog, player = Probe(catalog_trace, process), Probe(player_trace, process)
    catalog_hwnd = None
    updated_history = None
    try:
        catalog_process = process
        if visitor:
            pid, store, login = catalog.until(lambda: next(iter(catalog.rows('visitor-probe')), None))
            assert (store, login) == ('0', '0')
            catalog_process = SimpleNamespace(pid=int(pid))
            if startup:
                startup.observe("catalog", catalog_process.pid)
        catalog_hwnd = catalog.until(lambda: desk.window(catalog_process))
        desk.user.SetForegroundWindow(catalog_hwnd)
        search = catalog.until(lambda: next(iter(catalog.rows('catalog-controls')), None))
        if not visitor:
            state = 'unavailable' if restart_library else ('signed_in' if signed else 'signed_out')
            catalog.until(lambda: ['startup', state] in catalog.rows('catalog-account-result') or None)
            assert requests.count('account') == int(signed)
        if visitor:
            catalog.until(lambda: has_rows(catalog, 'catalog-library-state', 1))
            assert all(row[0] == '0' for row in catalog.rows('catalog-library-state'))

            def latest(name):
                return next((r[1:] for r in reversed(catalog.rows('catalog-shell-control'))
                             if r[0] == 'catalog-' + name), None)

            # The panel changes a frame ahead of its layout. Both panels have a
            # Back button, but only the settings one belongs to the header.
            settings = catalog.until(lambda: latest('settings'))
            search_back = catalog.until(lambda: latest('back'))
            desk.click(catalog_hwnd, *map(int, settings))
            catalog.until(lambda: catalog.rows('catalog-shell')[-1][0] == 'settings'
                          and latest('settings') != settings and latest('back') != search_back or None)
            assert not any(row[0] in ('catalog-signin', 'catalog-account', 'catalog-recheck')
                           for row in catalog.rows('catalog-shell-control'))
            desk.click(catalog_hwnd, *map(int, latest('back')))
            catalog.until(lambda: catalog.rows('catalog-shell')[-1][0] == 'search'
                          and latest('settings') == settings and latest('back') == search_back or None)
        qx, qy, sx, sy, lx, ly = map(int, search[:6])
        desk.click(catalog_hwnd, qx, qy)
        for ch in 'synthetic':
            desk.post(catalog_hwnd, 0x0102, ord(ch), 1)
        desk.click(catalog_hwnd, sx, sy)
        catalog.until(lambda: ['ready', '0', '32'] in catalog.rows('catalog-response') or None)
        card = catalog.until(lambda: next((row for row in catalog.rows('catalog-card')
                                           if row[0] == VIDEO_ID), None))
        tx, ty, dx, dy = map(int, card[1:5])
        catalog.until(lambda: any(row[0] == 'card-' + VIDEO_ID
                                  and ' '.join(row[2:]).endswith(
                                      '1|投稿日時 2025-01-02 03:04 +09:00|ユーザーID 987650002|再生数 5000000000 コメント数 0')
                                  for row in catalog.rows('catalog-metadata')) or None)
        initial_view = catalog.rows('catalog-view')[-1]
        if signed:
            desk.click(catalog_hwnd, dx, dy + 24)
            key(desk, catalog_hwnd, 32, 0x39)
            via = 'keyboard'
        elif denied:
            desk.click(catalog_hwnd, dx, dy)
            detail = catalog.until(lambda: next(iter(catalog.rows('catalog-detail')), None))
            assert detail[0] == VIDEO_ID and detail[5:] == ['2025-01-02', '2']
            assert not catalog.rows('gui-child')
            bx, by = map(int, detail[3:5])
            desk.click(catalog_hwnd, bx, by)
            via = 'button'
        else:
            # Leaving the picture while the button is down must not queue a launch.
            start = (ty << 16) | tx
            moved = (ty << 16) | (tx + 35)
            desk.post(catalog_hwnd, 0x0201, 1, start)
            desk.post(catalog_hwnd, 0x0200, 1, moved)
            desk.post(catalog_hwnd, 0x0202, 0, moved)
            desk.click(catalog_hwnd, tx, ty)
            via = 'thumbnail'
        first_child = catalog.until(lambda: next(iter(catalog.rows('gui-child')), None))
        assert catalog.rows('catalog-play') == [[via, VIDEO_ID]]
        child = SimpleNamespace(pid=int(first_child[0]))
        if startup:
            startup.observe("player", child.pid)
        hwnd = catalog.until(lambda: desk.window(child))
        assert hwnd != catalog_hwnd
        desk.user.SetForegroundWindow(hwnd)
        controls = player.until(lambda: next(iter(player.rows('service-gui-controls')), None))
        px, py, qx, qy, rx, ry, rw, ix, iy, fx, fy, cx, cy, vx, vy, vw, lx, ly = map(int, controls)

        if watch_gate is not None:
            catalog.until(lambda: 'guest' in requests or None)
            assert not read_history(work) and not player.rows('mf-frame') and not pairs
            watch_gate.set()

        if restart_library or watch_error:
            player.until(lambda: has_rows(player, 'service-watch-failure', 1)
                         or has_rows(player, 'mf-frame', 1))
            routes = [r for r in requests if r in ('guest', 'signed-watch', 'wrong-watch-route')]
            print(f'Account startup={state} watch_error={watch_error} routes={routes} '
                  f'grants={len(pairs)} frame={bool(player.rows("mf-frame"))}', flush=True)
            assert routes == ([] if restart_library else ['signed-watch'])
            assert player.rows('service-watch-failure') and not player.rows('mf-frame') and not pairs
            final = 'signed_out' if watch_error == 401 else state
            catalog.until(lambda: catalog.rows('catalog-shell')[-1][1:3] == [final, 'false'] or None)
            assert not catalog.rows('catalog-history-recorded')
            assert read_history(restart_library or work) == (prior if restart_library else [])
            assert requests.count('account') == 1
            desk.post(hwnd, 0x0010)
            catalog.until(lambda: has_rows(catalog, 'gui-child-closed', 1))
            print(f'Playback refused, account={final}, no new history', flush=True)
            return

        if denied:
            player.until(lambda: has_rows(player, 'service-watch-failure', 1))
            assert not player.rows('mf-frame') and 'guest' in requests and not pairs
            assert not catalog.rows('catalog-history-recorded') and not read_history(work)
            desk.click(hwnd, cx, cy)
            catalog.until(lambda: has_rows(catalog, 'gui-child-closed', 1))
            assert desk.window(catalog_process) == catalog_hwnd and desk.window(child) is None
            print('Denied watch displayed its error and returned to the catalog with no HLS grant', flush=True)
            return

        started = player.until(lambda: player.clock(lambda at, paused, seeking, ended:
                                                     at >= .55 and not paused))
        player.until(lambda: has_rows(player, 'service-comments', 1))
        assert player.rows('service-comments') == [[str(len(CUE_TIMES))]]
        colors = player.until(lambda: n if (n := region_colors(desk, hwnd, ix, iy)) >= 5 else None)
        player.until(lambda: has_rows(player, 'mf-overlay', 1))
        assert 'audio.m3u8' in requests
        if not visitor:
            catalog.until(lambda: has_rows(catalog, 'catalog-history-recorded', 1))
            first_history = read_history(work)
            assert len(first_history) == 1 and first_history[0]['video_id'] == VIDEO_ID
            assert first_history[0]['watched_at_ms'] > 0 and first_history[0]['name']
        if signed or visitor:
            if visitor:
                assert 'guest' in requests and 'signed-watch' not in requests and len(pairs) == 1
                assert any(row[2] == '1' for row in player.rows('mf-frame'))
            else:
                assert 'signed-watch' in requests and 'guest' not in requests and len(pairs) == 1
            if startup:
                assert visitor and not signed
                startup.play(player, started, colors)
                desk.post(hwnd, 0x0010)
                catalog.until(lambda: has_rows(catalog, 'gui-child-closed', 1))
                assert catalog.rows('gui-child-closed') == [['1', '0']]
                return
            # This Japanese batch needs multiple packets in addition to prepare and open.
            catalog.until(lambda: has_rows(catalog, 'gui-packet-accepted', 4))
            desk.click(hwnd, px, py)
            player.until(lambda: player.clock(lambda at, paused, seeking, ended: paused and not ended))
            desk.click(hwnd, lx, ly)
            chosen = player.until(lambda: row if (row := list_state(player)) and
                                  row[0] == 0 and row[1] >= 0 else None)
            key(desk, hwnd, 13, 0x1c)
            comment_at = CUE_TIMES[chosen[1]] / 1000
            player.until(lambda: player.clock(lambda at, paused, seeking, ended:
                                               abs(at - comment_at) < .32 and paused and not seeking))
            def ng_state(expected):
                rows = player.rows('mf-ng')
                if rows and list(map(int, rows[-1][:4])) == expected:
                    return list(map(int, rows[-1][4:]))

            controls = player.until(lambda: ng_state([0, 0, -1, 60]))
            desk.click(hwnd, *controls[4:6])
            player.until(lambda: ng_state([0, 1, -1, 40]))
            file = work / 'niconico-desktop-v-fixture' / 'comment-ng-v1.txt'
            if not visitor:
                assert 'fixture-user' not in file.read_text()
                assert file.read_text().splitlines()[1].startswith(VIDEO_ID + '/')
            # A new process loads a normal rule and forgets a visitor rule.
            # Do not let old probe output satisfy this.
            desk.post(hwnd, 0x0010)
            catalog.until(lambda: has_rows(catalog, 'gui-child-closed', 1))
            player_trace.rename(work / 'first-player.trace')
            desk.user.SetForegroundWindow(catalog_hwnd)
            desk.click(catalog_hwnd, tx, ty)
            catalog.until(lambda: has_rows(catalog, 'gui-child', 2))
            reopened = SimpleNamespace(pid=int(catalog.rows('gui-child')[-1][0]))
            assert reopened.pid != child.pid
            hwnd = catalog.until(lambda: desk.window(reopened))
            desk.user.SetForegroundWindow(hwnd)
            if visitor:
                player.until(lambda: ng_state([0, 0, -1, 60]))
                assert requests.count('guest') == 2 and 'signed-watch' not in requests
                desk.post(hwnd, 0x0010)
                catalog.until(lambda: has_rows(catalog, 'gui-child-closed', 2))
                print('Visitor guest-only search, D3D11 HLS, audio track, comments, memory NG 60 -> 40 -> 60',
                      flush=True)
                assert player.rows('service-comment-result') == [['0', '0', '0', '1', '60']]
                player_trace.rename(work / 'reopened-player.trace')
                # A large cumulative counter is not a promise that any rows
                # were returned. Each quality change starts a fresh generation.
                tile = catalog.until(lambda: next((row for row in reversed(catalog.rows('catalog-card'))
                                                   if row[0] == SECOND_VIDEO), None))
                desk.user.SetForegroundWindow(catalog_hwnd)
                desk.click(catalog_hwnd, *map(int, tile[1:3]))
                catalog.until(lambda: has_rows(catalog, 'gui-child', 3))
                second = SimpleNamespace(pid=int(catalog.rows('gui-child')[-1][0]))
                hwnd = catalog.until(lambda: desk.window(second))
                desk.user.SetForegroundWindow(hwnd)
                buttons = player.until(lambda: next(iter(player.rows('service-gui-controls')), None))
                expected_reports = [['1', '0', '2', '1', '0'], ['22', '403', '2', '0', '0'],
                                    ['3', '0', '2', '1', '2']]
                for i, expected in enumerate(expected_reports, 1):
                    if i > 1:
                        desk.click(hwnd, *map(int, buttons[2:4]))
                    player.until(lambda: has_rows(player, 'service-comment-result', i))
                    assert player.rows('service-comment-result') == expected_reports[:i]
                    frames = len(player.rows('mf-frame'))
                    player.until(lambda: has_rows(player, 'mf-frame', frames + 4))
                    assert not player.rows('service-watch-failure')
                    player.until(lambda: ng_state([0, 0, -1, 0]) if i < 3 else
                                 any(row[3] == '2' for row in player.rows('mf-ng')) or None)
                assert requests.count('other-comments') == 3 and 'signed-watch' not in requests
                desk.post(hwnd, 0x0010)
                catalog.until(lambda: has_rows(catalog, 'gui-child-closed', 3))
                print('Second guest video: empty C01, HTTP C22/403, mixed C03 with two valid rows; MF kept rendering',
                      flush=True)
                return
            controls = player.until(lambda: ng_state([0, 1, -1, 40]))
            assert player.rows('service-comments') == [['60']]
            assert not any(row[3] == '60' for row in player.rows('mf-ng'))
            desk.click(hwnd, *controls[:2])
            manager = player.until(lambda: ng_state([1, 1, -1, 40]))
            desk.click(hwnd, *manager[2:4])
            player.until(lambda: ng_state([1, 1, 0, 40]))
            desk.click(hwnd, *manager[4:6])
            player.until(lambda: ng_state([1, 0, -1, 60]))
            assert file.read_text().splitlines() == ['NiconicoDesktopV NG 1']
            desk.click(hwnd, *manager[:2])
            player.until(lambda: ng_state([0, 0, -1, 60]))
            print('Isolated HLS NG add, fresh player and removal: 60 -> 40 -> 40 -> 60', flush=True)
            desk.post(hwnd, 0x0010)
            catalog.until(lambda: has_rows(catalog, 'gui-child-closed', 2))
            assert requests.count('account') == 1 and requests.count('signed-watch') == len(pairs) == 2
            assert 'guest' not in requests and 'wrong-watch-route' not in requests
            print('One validated synthetic sign-in, two signed HLS plays, Japanese comments, '
                  f'MF clock={started}, colors={colors}', flush=True)
            return
        desk.click(hwnd, ix, iy)
        pause = player.until(lambda: player.clock(lambda at, paused, seeking, ended: paused and not ended))
        check_fullscreen(desk, hwnd, player)
        assert abs(player.clock(lambda at, paused, seeking, ended: paused and not ended) - pause) < .08
        key(desk, hwnd, 32, 0x39)
        player.until(lambda: player.clock(lambda at, paused, seeking, ended: not paused and not ended))
        desk.click(hwnd, px, py)
        player.until(lambda: player.clock(lambda at, paused, seeking, ended: paused and not ended))
        desk.click(hwnd, rx + int(.10 * rw), ry)
        player.until(lambda: player.clock(lambda at, paused, seeking, ended: .55 < at < 1.1 and paused and not seeking))
        key(desk, hwnd, 39, 0x14d)
        player.until(lambda: player.clock(lambda at, paused, seeking, ended: 5.5 < at < 6.2 and paused and not seeking))
        key(desk, hwnd, 34, 0x151)
        player.until(lambda: player.clock(lambda at, paused, seeking, ended: at < .25 and paused and not seeking))
        key(desk, hwnd, 39, 0x14d)
        player.until(lambda: player.clock(lambda at, paused, seeking, ended: 4.8 < at < 5.25 and paused and not seeking))
        key(desk, hwnd, 36, 0x147)
        player.until(lambda: player.clock(lambda at, paused, seeking, ended: at < .25 and paused and not seeking))
        desk.click(hwnd, rx + int(.50 * rw), ry)
        seek = player.until(lambda: player.clock(lambda at, paused, seeking, ended:
                                                 3.6 <= at <= 4.5 and paused and not seeking))
        desk.click(hwnd, vx + 3, vy)
        player.until(lambda: has_rows(player, 'mf-volume', 1))
        assert float(player.rows('mf-volume')[-1][0]) <= .15
        desk.click(hwnd, vx + int(vw * .68), vy)
        player.until(lambda: has_rows(player, 'mf-volume', 2))
        volume = float(player.rows('mf-volume')[-1][0])
        assert .45 <= volume <= .85, volume
        key(desk, hwnd, ord('M'), 0x32)
        player.until(lambda: ['1', '0.00'] in player.rows('mf-mute') or None)
        key(desk, hwnd, ord('M'), 0x32)
        player.until(lambda: ['0', f'{volume:.2f}'] in player.rows('mf-mute') or None)

        desk.click(hwnd, fx, fy)
        disabled = player.until(lambda: state if (state := list_state(player)) and state[0] == 0 else None)
        wheel_down(desk, hwnd, lx, ly)
        scrolled = player.until(lambda: state if (state := list_state(player)) and state[0] == 0
                                and state[2] > disabled[2] + .02 else None)
        desk.click(hwnd, lx, ly)
        manual = player.until(lambda: state if (state := list_state(player)) and state[0] == 0
                              and state[1] >= 0 and state[1] != scrolled[1]
                              and abs(state[2] - scrolled[2]) < .03 else None)
        choose_speed(desk, hwnd, player, 3, '1.25')
        desk.click(hwnd, qx, qy)
        player.until(lambda: has_rows(player, 'service-open', 2))
        player.until(lambda: has_rows(player, 'service-comments', 2))
        assert abs(float(player.rows('service-volume')[-1][0]) - volume) < .02
        restored = player.until(lambda: player.clock(lambda at, paused, seeking, ended:
                                                      abs(seek - at) < .35 and paused and not seeking))
        player.until(lambda: has_rows(player, 'mf-rate', 2))
        assert player.rows('mf-rate') == [['3', '1.25'], ['3', '1.25']]
        print('HLS speed 1.25x restored after quality change while paused', flush=True)
        preserved = player.until(lambda: state if (state := list_state(player)) and state[:2] == manual[:2]
                                 and abs(state[2] - manual[2]) < .08 else None)
        assert pairs[:2] == [[['v-low', 'a'], ['v-high', 'a']], [['v-low', 'a']]], pairs
        assert len(catalog.rows('gui-child')) == 1

        if check_volume:
            # A manually selected comment can retain keyboard focus after restore.
            mx, my = map(int, player.rows('mf-audio-controls')[-1][-2:])
            desk.click(hwnd, mx, my)
            player.until(lambda: player.rows('mf-mute')[-1] == ['1', '0.00'] or None)
        desk.click(hwnd, qx, qy)
        player.until(lambda: has_rows(player, 'service-comments', 3))
        if check_volume:
            player.until(lambda: len(levels(native)) >= 6 or None)
            rows = levels(native)
            print(f'HLS native startup and ready volumes {rows}, slider {volume}', flush=True)
            assert len(rows) == 6
            for index, wanted in enumerate((.75, volume, 0)):
                source, ready = rows[2*index:2*index+2]
                assert source[0] == 'source' and ready[0] == 'ready'
                assert abs(source[1] - wanted) < .006 and abs(ready[1] - wanted) < .006
            player.until(lambda: player.clock(lambda at, paused, seeking, ended:
                                              paused and not seeking and abs(seek - at) < .35))
        changed = player.until(lambda: state if (state := list_state(player)) and state[:2] == (0, -1)
                               and state[2] == 0 else None)
        assert pairs[-1] == [['v-high', 'a']], pairs
        frames = player.rows('mf-frame')
        assert len(frames) >= 15 and all(row[2] == '1' for row in frames)
        desk.click(hwnd, cx, cy)
        catalog.until(lambda: has_rows(catalog, 'gui-child-closed', 1))
        assert desk.window(process) == catalog_hwnd and desk.window(child) is None
        assert catalog.rows('catalog-view')[-1] == initial_view
        assert requests.count('search') == 1
        assert read_history(work) == first_history
        assert len(catalog.rows('catalog-history-recorded')) == 1
        desk.user.SetForegroundWindow(catalog_hwnd)
        desk.click(catalog_hwnd, tx, ty)
        catalog.until(lambda: has_rows(catalog, 'gui-child', 2))
        next_child = SimpleNamespace(pid=int(catalog.rows('gui-child')[-1][0]))
        assert next_child.pid != child.pid
        assert catalog.rows('catalog-play')[-1] == ['thumbnail', VIDEO_ID]
        next_hwnd = catalog.until(lambda: desk.window(next_child))
        player.until(lambda: player.clock(lambda at, paused, seeking, ended: at >= .5 and not paused))
        desk.post(next_hwnd, 0x0010)
        catalog.until(lambda: has_rows(catalog, 'gui-child-closed', 2))
        catalog.until(lambda: has_rows(catalog, 'catalog-history-recorded', 2))
        updated_history = read_history(work)
        assert len(updated_history) == 1 and updated_history[0]['video_id'] == VIDEO_ID
        assert updated_history[0]['watched_at_ms'] > first_history[0]['watched_at_ms']
        print(json.dumps(dict(started=started, seek=seek, restored=restored, colors=colors, volume=volume,
                              manual=manual, preserved=preserved, changed=changed, frames=len(frames),
                              reopened=True, audio_track=True)), flush=True)
    except (AssertionError, OSError, TypeError):
        if startup:
            raise
        for trace in (catalog_log, catalog_trace, player_trace):
            if trace.exists():
                tail = trace.read_text(encoding='utf-8', errors='replace')[-4500:]
                print(tail.encode('ascii', 'backslashreplace').decode('ascii'), flush=True)
        raise
    finally:
        if watch_gate is not None:
            watch_gate.set()
        if catalog_hwnd and process.poll() is None:
            desk.post(catalog_hwnd, 0x0010)
        try:
            process.wait(timeout=8)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=6)
            raise
        if visitor:
            assert process.returncode == 0
            verify_decoys(state)
            assert not catalog.rows('catalog-history-recorded')
    if updated_history is not None:
        assert_history_after_restart(command, env, work, desk, updated_history)
        print('View history created, unchanged by seek/quality, updated by a fresh play, and loaded after restart',
              flush=True)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('--visitor', action='store_true')
    for name in ('app', 'font', 'ffmpeg', 'work'):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    args.work.mkdir()
    generated = args.work / 'media'
    generated.mkdir()
    files = media(args.ffmpeg.resolve(), generated.resolve())
    for name, denied, signed in (('guest', False, False), ('denied', True, False), ('signed', False, True)):
        if args.visitor and signed:
            continue
        case = args.work / name
        case.mkdir()
        # Also exercise the split Japanese batch with the guest endpoint.
        # Setting signed=True here would change the required cookie and watch route.
        watch_gate = Event() if not args.visitor and not signed and not denied else None
        with upstream(files, denied=denied, signed=signed, catalog=True, watch_gate=watch_gate,
                      account_code=200 if signed else None,
                      long_comments=args.visitor, two_videos=args.visitor and not denied) as (port, requests, pairs):
            exercise(args.app, args.font, case, port, requests, pairs, denied=denied, signed=signed,
                     visitor=args.visitor, watch_gate=watch_gate)
    if not args.visitor:
        for error in (401, 403):
            case = args.work / f'signed-watch-{error}'
            case.mkdir()
            with upstream(files, signed=True, catalog=True, account_code=200,
                          watch_error=error) as (port, requests, pairs):
                exercise(args.app, args.font, case, port, requests, pairs, signed=True, watch_error=error)
        # Same synthetic app store, fresh catalog process and account check.
        # Public playback would succeed if the GUI silently switched to guest.
        case = args.work / 'restart-unavailable'
        case.mkdir()
        with upstream(files, catalog=True, account_code=503) as (port, requests, pairs):
            exercise(args.app, args.font, case, port, requests, pairs, signed=True,
                     restart_library=args.work / 'signed')


if __name__ == '__main__':
    main()
