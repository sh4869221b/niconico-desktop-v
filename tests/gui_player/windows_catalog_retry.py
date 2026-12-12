"""Check the Windows catalog's explicit retry using the existing local HLS and 403 fixtures."""

from argparse import ArgumentParser
import ctypes as c
from ctypes import wintypes as w
import os
from pathlib import Path
from threading import Event
from types import SimpleNamespace
from unittest.mock import patch

from catalog_shell import Probe, session
from windows_mf_gui import check_fullscreen
from windows_presentation import Screen
from windows_watch_gui import SECOND_VIDEO, VIDEO_ID, catalog_snapshot, media, upstream
from windows_watch_stream_gui import read_history, wait_for_child_close


def reference_snapshot(query):
    # Render the literal Japanese prompt in the same font and positions via
    # ordinary synthetic descriptions. No player has been opened at this point.
    status, total, rows = catalog_snapshot(query)
    for row in rows[:2]:
        row['description'] = 'サムネイルで再試行　' + row['description']
    return status, total, rows


def card_ink(ui, tile):
    # The lower half of the text column, excluding artwork and focus borders.
    # Keep only the foreground mask in memory, never save desktop images.
    desk = ui.desktop
    width, height = 168, 70
    point = w.POINT(tile[0] + 64, tile[1])
    assert desk.user.ClientToScreen(ui.window, c.byref(point))
    screen = Screen(desk, width, height)
    try:
        assert desk.gdi.BitBlt(screen.mem, 0, 0, width, height, screen.dc, point.x, point.y, 0x00CC0020)
        return bytes((desk.gdi.GetPixel(screen.mem, x, y) & 255) < 160
                     for y in range(height) for x in range(width))
    finally:
        screen.close()


def exercise(app, font, files, work):
    trace = work / 'player.trace'
    os.environ['NICO_GUI_WATCH_TRACE'] = str(trace)
    gate = Event()
    gate.set()
    # The server checks the truth value on each request.
    refusals = [403]
    with upstream(files, catalog=True, two_videos=True, denied=refusals, watch_gate=gate) as (port, requests, pairs), \
            session(app, font, port, work, None, 'retry') as (catalog, ui):
        desk = ui.desktop
        player = Probe(trace, catalog.process)

        def activate(hwnd):
            desk.user.SetForegroundWindow(hwnd)
            catalog.until(lambda: desk.user.GetForegroundWindow() == hwnd or None)

        def open_player(attempt, tile=None):
            activate(ui.window)
            ui.click(*(tile or catalog.rows('catalog-detail')[-1][3:5]))
            catalog.until(lambda: len(catalog.rows('gui-child')) == attempt or None)
            pid = int(catalog.rows('gui-child')[-1][0])
            hwnd = catalog.until(lambda: desk.window(SimpleNamespace(pid=pid)))
            activate(hwnd)
            controls = player.until(lambda: next(iter(player.rows('service-gui-controls')), None))
            return hwnd, tuple(map(int, controls[11:13]))

        def returned(attempt, generation, view='detail'):
            wait_for_child_close(catalog, attempt, generation)
            assert len(catalog.rows('gui-child-closed')) == attempt
            assert desk.window(catalog.process) == ui.window
            current = catalog.rows('catalog-view')[-1]
            assert (current if view == 'detail' else current[:2]) == [view, VIDEO_ID]
            assert requests.count('guest') == generation
            trace.rename(work / f'player-{attempt}.trace')

        activate(ui.window)
        ui.edit_query('synthetic')
        search = catalog.rows('catalog-controls')[0][2:4]
        with patch('windows_watch_gui.catalog_snapshot', reference_snapshot):
            ui.click(*search)
            catalog.until(lambda: ['ready', '0', '32'] in catalog.rows('catalog-response') or None)
        ids = (VIDEO_ID, SECOND_VIDEO)
        cards = [catalog.until(lambda: next((r for r in catalog.rows('catalog-card')
                                            if r[0] == video), None)) for video in ids]
        tiles = [tuple(map(int, card[1:3])) for card in cards]

        def visible():
            if desk.user.GetForegroundWindow() == ui.window:
                masks = tuple(card_ink(ui, tile) for tile in tiles)
                if all(sum(mask) > 100 for mask in masks):
                    return masks

        def check_cards(first, second):
            activate(ui.window)
            catalog.until(lambda: visible() == (first, second) or None)

        reference = catalog.until(visible)
        ui.click(*search)
        catalog.until(lambda: catalog.rows('catalog-response').count(['ready', '0', '32']) == 2 or None)
        plain = catalog.until(lambda: masks if (masks := visible()) and
                              all(a != b for a, b in zip(masks, reference)) else None)
        delta = [sum(x != y for x, y in zip(a, b)) for a, b in zip(reference, plain)]
        assert min(delta) > 100, delta
        print(f'List reference vs ordinary text changed {delta} foreground pixels', flush=True)

        # The thumbnail need not be on the currently selected row. Refuse each
        # in turn, keeping the selection on the first result throughout.
        for i, tile in enumerate(tiles):
            hwnd, close = open_player(i + 1, tile)
            assert catalog.rows('catalog-play')[-1] == ['thumbnail', ids[i]]
            player.until(lambda: player.rows('service-watch-failure') or None)
            desk.click(hwnd, *close)
            returned(i + 1, i + 1, 'results')
            expected = list(plain)
            expected[i] = reference[i]
            check_cards(*expected)
            print(f'403 on row {i+1}: only its prompt matched, other row unchanged', flush=True)

        # Return the ordinary refusal only after the user has cancelled.
        gate.clear()
        try:
            # Another point on the same thumbnail avoids double-click suppression.
            x, y = tiles[1]
            hwnd, _ = open_player(3, (x + 10, y))
            catalog.until(lambda: requests.count('guest') == 3 or None)
            assert catalog.rows('catalog-play')[-1] == ['thumbnail', SECOND_VIDEO]
            check_cards(*plain)
            assert not pairs and not player.rows('service-watch-failure') and not player.rows('mf-frame')
            # The catalog is in front for the pixel check. WM_CLOSE works
            # without forcing a second foreground handoff to the player.
            desk.post(hwnd, 0x0010)
            returned(3, 3, 'results')
        finally:
            gate.set()
        check_cards(*plain)
        assert not pairs and not read_history(work)
        print('Both rows ordinary before retry response and after manual close, no visit', flush=True)

        card = cards[0]
        ui.click(*card[3:5])
        detail = catalog.until(lambda: next(iter(catalog.rows('catalog-detail')), None))
        # The detail play button fits its label. Use its actual new center to
        # activate the longer retry action, then check its original size returns.
        original = int(detail[3])
        hwnd, close = open_player(4)
        player.until(lambda: player.rows('service-watch-failure') or None)
        catalog.until(lambda: int(catalog.rows('catalog-detail')[-1][3]) > original or None)
        retry = int(catalog.rows('catalog-detail')[-1][3])
        assert not pairs and not player.rows('mf-frame') and not read_history(work)
        desk.click(hwnd, *close)
        returned(4, 4)
        assert int(catalog.rows('catalog-detail')[-1][3]) == retry
        print(f'403 returned to detail, play center {original} -> retry {retry}, no grant or visit', flush=True)

        refusals.clear()
        gate.clear()
        try:
            hwnd, _ = open_player(5)
            catalog.until(lambda: requests.count('guest') == 5 or None)
            catalog.until(lambda: int(catalog.rows('catalog-detail')[-1][3]) == original or None)
            assert not pairs and not player.rows('mf-frame') and not player.rows('service-watch-failure')
            print('Detail retry restored ordinary play before HLS response', flush=True)
        finally:
            gate.set()
        at = player.until(lambda: player.clock(lambda t, paused, seeking, ended: t > .55 and not paused))
        player.until(lambda: player.rows('mf-frame') or None)
        check_fullscreen(desk, hwnd, player)
        catalog.until(lambda: len(catalog.rows('catalog-history-recorded')) == 1 or None)
        assert int(catalog.rows('catalog-detail')[-1][3]) == original
        visits = read_history(work)
        assert len(visits) == 1 and visits[0]['video_id'] == VIDEO_ID
        print(f'Retry reached HLS at {at:.3f}s and Esc restored the window', flush=True)

        refusals.append(403)
        quality = player.rows('service-gui-controls')[-1][2:4]
        desk.click(hwnd, *map(int, quality))
        player.until(lambda: player.rows('service-watch-failure') == [['6']] or None)
        catalog.until(lambda: int(catalog.rows('catalog-detail')[-1][3]) == retry or None)
        assert len(pairs) == 1 and len(catalog.rows('gui-child')) == 5
        assert len(catalog.rows('catalog-history-recorded')) == 1
        assert read_history(work) == visits
        desk.post(hwnd, 0x0010)
        returned(5, 6)
        assert int(catalog.rows('catalog-detail')[-1][3]) == retry
        print('Quality change refused in generation 6, retry offered and original visit preserved', flush=True)

        gate.clear()
        try:
            hwnd, close = open_player(6)
            catalog.until(lambda: requests.count('guest') == 7 or None)
            assert not player.rows('mf-frame') and not player.rows('service-watch-failure')
            desk.click(hwnd, *close)
            returned(6, 7)
        finally:
            gate.set()
        assert int(catalog.rows('catalog-detail')[-1][3]) == original
        assert read_history(work) == visits
        assert len(catalog.rows('catalog-history-recorded')) == 1
        print('User closed while preparing, no retry label or extra visit', flush=True)

        hwnd, close = open_player(7)
        player.until(lambda: player.rows('service-watch-failure') == [['8']] or None)
        catalog.until(lambda: int(catalog.rows('catalog-detail')[-1][3]) == retry or None)
        desk.click(hwnd, *close)
        returned(7, 8)
        assert int(catalog.rows('catalog-detail')[-1][3]) == retry

        activate(ui.window)
        ui.button('settings')
        catalog.until(lambda: catalog.rows('catalog-shell')[-1][0] == 'settings' or None)
        ui.button('recheck')
        catalog.until(lambda: ['recheck', 'unavailable'] in catalog.rows('catalog-account-result') or None)
        ui.key('Escape')
        catalog.until(lambda: catalog.rows('catalog-shell')[-1][0] == 'search' or None)
        assert int(catalog.rows('catalog-detail')[-1][3]) == retry
        ui.button('settings')
        catalog.until(lambda: catalog.rows('catalog-shell')[-1][0] == 'settings' or None)
        ui.button('account')
        catalog.until(lambda: ['settings', 'signed_out'] in catalog.rows('catalog-account-result') or None)
        ui.key('Escape')
        catalog.until(lambda: catalog.rows('catalog-shell')[-1][0] == 'search' or None)
        catalog.until(lambda: int(catalog.rows('catalog-detail')[-1][3]) == original or None)
        assert catalog.rows('catalog-view')[-1] == ['detail', VIDEO_ID]
        assert requests.count('guest') == 8 and len(pairs) == 1
        assert read_history(work) == visits
        print('Offline recheck kept retry; synthetic account reset cleared it without another playback or visit',
              flush=True)


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    for name in ('app', 'font', 'ffmpeg', 'work'):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    generated = args.work / 'media'
    generated.mkdir(parents=True)
    exercise(args.app, args.font, media(args.ffmpeg.resolve(), generated.resolve()), args.work)
