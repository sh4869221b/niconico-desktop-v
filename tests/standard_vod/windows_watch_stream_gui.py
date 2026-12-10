"""Exercise the opt-in D3D11 vlang/gui player through the ordinary catalog."""

from argparse import ArgumentParser
import json
import os
from pathlib import Path
import subprocess
from types import SimpleNamespace

from windows_mf_gui import Probe, region_colors
from windows_presentation import Desktop
from windows_watch_gui import CUE_TIMES, VIDEO_ID, media, upstream, wheel_down


def has_rows(probe, label, count):
    return True if len(probe.rows(label)) >= count else None


def list_state(probe):
    rows = probe.rows('service-gui-list')
    if rows:
        follow, row, offset = rows[-1]
        return int(follow), int(row), float(offset)
    return None


def exercise(app, font, work, port, requests, pairs, denied=False, signed=False):
    catalog_trace, player_trace = work / 'catalog.trace', work / 'player.trace'
    env = dict(os.environ, NICONICO_UI_FONT=str(font), NICO_WATCH_UI_TRACE=str(catalog_trace),
               NICO_GUI_WATCH_TRACE=str(player_trace))
    if signed:
        env['NICO_WATCH_SYNTHETIC_SESSION'] = '1'
    desk = Desktop()
    catalog_log = work / 'catalog.log'
    with catalog_log.open('wb') as output:
        process = subprocess.Popen([app, '--watch-ui-fixture', str(port), '--gui-stream'], env=env,
                                   stdout=output, stderr=subprocess.STDOUT)
    catalog, player = Probe(catalog_trace, process), Probe(player_trace, process)
    catalog_hwnd = None
    try:
        catalog_hwnd = catalog.until(lambda: desk.window(process))
        desk.user.SetForegroundWindow(catalog_hwnd)
        search = catalog.until(lambda: next(iter(catalog.rows('catalog-controls')), None))
        qx, qy, sx, sy, lx, ly = map(int, search[:6])
        desk.click(catalog_hwnd, qx, qy)
        for ch in 'synthetic':
            desk.post(catalog_hwnd, 0x0102, ord(ch), 1)
        desk.click(catalog_hwnd, sx, sy)
        catalog.until(lambda: ['ready', '0', '32'] in catalog.rows('catalog-response') or None)
        desk.click(catalog_hwnd, lx, ly)
        detail = catalog.until(lambda: next((row for row in catalog.rows('catalog-detail')
                                             if row[0] == VIDEO_ID), None))
        tx, ty, bx, by = map(int, detail[1:5])
        assert detail[5:] == ['2025-01-02', '2']
        catalog.until(lambda: ['1'] in catalog.rows('catalog-thumbnail') or None)
        if signed:
            desk.post(catalog_hwnd, 0x0100, 13, 0x001c0001)
            desk.post(catalog_hwnd, 0x0101, 13, 0xc01c0001)
            via = 'keyboard'
        elif denied:
            desk.click(catalog_hwnd, bx, by)
            via = 'button'
        else:
            desk.click(catalog_hwnd, tx, ty)
            via = 'thumbnail'
        first_child = catalog.until(lambda: next(iter(catalog.rows('gui-child')), None))
        assert catalog.rows('catalog-play') == [[via, VIDEO_ID]]
        child = SimpleNamespace(pid=int(first_child[0]))
        hwnd = catalog.until(lambda: desk.window(child))
        assert hwnd != catalog_hwnd
        desk.user.SetForegroundWindow(hwnd)
        controls = player.until(lambda: next(iter(player.rows('service-gui-controls')), None))
        px, py, qx, qy, rx, ry, rw, ix, iy, fx, fy, cx, cy, vx, vy, vw, lx, ly = map(int, controls)

        if denied:
            player.until(lambda: has_rows(player, 'service-watch-failure', 1))
            assert not player.rows('mf-frame') and 'guest' in requests and not pairs
            desk.click(hwnd, cx, cy)
            catalog.until(lambda: has_rows(catalog, 'gui-child-closed', 1))
            assert desk.window(process) == catalog_hwnd and desk.window(child) is None
            print('Denied watch displayed its error and returned to the catalog with no HLS grant', flush=True)
            return

        started = player.until(lambda: player.clock(lambda at, paused, seeking, ended:
                                                     at >= .55 and not paused))
        player.until(lambda: has_rows(player, 'service-comments', 1))
        assert player.rows('service-comments') == [[str(len(CUE_TIMES))]]
        colors = player.until(lambda: n if (n := region_colors(desk, hwnd, ix, iy)) >= 5 else None)
        player.until(lambda: has_rows(player, 'mf-overlay', 1))
        assert 'audio.m3u8' in requests
        if signed:
            assert 'signed-watch' in requests and 'guest' not in requests and len(pairs) == 1
            # This Japanese batch needs multiple packets in addition to prepare and open.
            catalog.until(lambda: has_rows(catalog, 'gui-packet-accepted', 4))
            desk.post(hwnd, 0x0010)
            catalog.until(lambda: has_rows(catalog, 'gui-child-closed', 1))
            print('Synthetic signed-in watch displayed HLS and a multi-packet Japanese comment batch', flush=True)
            return
        desk.click(hwnd, px, py)
        player.until(lambda: player.clock(lambda at, paused, seeking, ended: paused and not ended))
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

        desk.click(hwnd, fx, fy)
        disabled = player.until(lambda: state if (state := list_state(player)) and state[0] == 0 else None)
        wheel_down(desk, hwnd, lx, ly)
        scrolled = player.until(lambda: state if (state := list_state(player)) and state[0] == 0
                                and state[2] > disabled[2] + .02 else None)
        desk.click(hwnd, lx, ly)
        manual = player.until(lambda: state if (state := list_state(player)) and state[0] == 0
                              and state[1] >= 0 and state[1] != scrolled[1]
                              and abs(state[2] - scrolled[2]) < .03 else None)
        desk.click(hwnd, qx, qy)
        player.until(lambda: has_rows(player, 'service-open', 2))
        player.until(lambda: has_rows(player, 'service-comments', 2))
        assert abs(float(player.rows('service-volume')[-1][0]) - volume) < .02
        restored = player.until(lambda: player.clock(lambda at, paused, seeking, ended:
                                                      abs(seek - at) < .35 and paused and not seeking))
        preserved = player.until(lambda: state if (state := list_state(player)) and state[:2] == manual[:2]
                                 and abs(state[2] - manual[2]) < .08 else None)
        assert pairs[:2] == [[['v-low', 'a'], ['v-high', 'a']], [['v-low', 'a']]], pairs
        assert len(catalog.rows('gui-child')) == 1

        desk.click(hwnd, qx, qy)
        player.until(lambda: has_rows(player, 'service-comments', 3))
        changed = player.until(lambda: state if (state := list_state(player)) and state[:2] == (0, -1)
                               and state[2] == 0 else None)
        assert pairs[-1] == [['v-high', 'a']], pairs
        frames = player.rows('mf-frame')
        assert len(frames) >= 15 and all(row[2] == '1' for row in frames)
        desk.click(hwnd, cx, cy)
        catalog.until(lambda: has_rows(catalog, 'gui-child-closed', 1))
        assert desk.window(process) == catalog_hwnd and desk.window(child) is None
        assert catalog.rows('catalog-detail')[-1][0] == VIDEO_ID
        assert requests.count('search') == 1
        desk.user.SetForegroundWindow(catalog_hwnd)
        desk.click(catalog_hwnd, bx, by)
        catalog.until(lambda: has_rows(catalog, 'gui-child', 2))
        next_child = SimpleNamespace(pid=int(catalog.rows('gui-child')[-1][0]))
        assert next_child.pid != child.pid
        assert catalog.rows('catalog-play')[-1] == ['button', VIDEO_ID]
        next_hwnd = catalog.until(lambda: desk.window(next_child))
        player.until(lambda: player.clock(lambda at, paused, seeking, ended: at >= .5 and not paused))
        desk.post(next_hwnd, 0x0010)
        catalog.until(lambda: has_rows(catalog, 'gui-child-closed', 2))
        print(json.dumps(dict(started=started, seek=seek, restored=restored, colors=colors, volume=volume,
                              manual=manual, preserved=preserved, changed=changed, frames=len(frames),
                              reopened=True, audio_track=True)), flush=True)
    except (AssertionError, OSError, TypeError):
        for trace in (catalog_log, catalog_trace, player_trace):
            if trace.exists():
                tail = trace.read_text(encoding='utf-8', errors='replace')[-4500:]
                print(tail.encode('ascii', 'backslashreplace').decode('ascii'), flush=True)
        raise
    finally:
        if catalog_hwnd and process.poll() is None:
            desk.post(catalog_hwnd, 0x0010)
        try:
            process.wait(timeout=8)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=6)
            raise


def main():
    parser = ArgumentParser(description=__doc__)
    for name in ('app', 'font', 'ffmpeg', 'work'):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    args.work.mkdir()
    generated = args.work / 'media'
    generated.mkdir()
    files = media(args.ffmpeg.resolve(), generated.resolve())
    for name, denied, signed in (('guest', False, False), ('denied', True, False), ('signed', False, True)):
        case = args.work / name
        case.mkdir()
        with upstream(files, denied=denied, signed=signed, catalog=True) as (port, requests, pairs):
            exercise(args.app, args.font, case, port, requests, pairs, denied=denied, signed=signed)


if __name__ == '__main__':
    main()
