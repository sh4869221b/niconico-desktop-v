"""Check the Windows catalog's explicit retry using the existing local HLS and 403 fixtures."""

from argparse import ArgumentParser
import os
from pathlib import Path
from threading import Event
from types import SimpleNamespace

from catalog_shell import Probe, session
from windows_mf_gui import check_fullscreen
from windows_watch_gui import VIDEO_ID, media, upstream
from windows_watch_stream_gui import read_history


def exercise(app, font, files, work):
    trace = work / 'player.trace'
    os.environ['NICO_GUI_WATCH_TRACE'] = str(trace)
    gate = Event()
    gate.set()
    # The server checks the truth value on each request. Clear it only after
    # the first refusal, keeping the same server, catalog and video.
    refusals = [403]
    with upstream(files, catalog=True, denied=refusals, watch_gate=gate) as (port, requests, pairs), \
            session(app, font, port, work, None, 'retry') as (catalog, ui):
        desk = ui.desktop
        player = Probe(trace, catalog.process)

        def activate(hwnd):
            desk.user.SetForegroundWindow(hwnd)
            catalog.until(lambda: desk.user.GetForegroundWindow() == hwnd or None)

        def open_player(attempt):
            activate(ui.window)
            ui.click(*catalog.rows('catalog-detail')[-1][3:5])
            catalog.until(lambda: len(catalog.rows('gui-child')) == attempt or None)
            pid = int(catalog.rows('gui-child')[-1][0])
            hwnd = catalog.until(lambda: desk.window(SimpleNamespace(pid=pid)))
            activate(hwnd)
            controls = player.until(lambda: next(iter(player.rows('service-gui-controls')), None))
            return hwnd, tuple(map(int, controls[11:13]))

        def returned(attempt):
            catalog.until(lambda: len(catalog.rows('gui-child-closed')) == attempt or None)
            assert desk.window(catalog.process) == ui.window
            assert catalog.rows('catalog-view')[-1] == ['detail', VIDEO_ID]
            assert requests.count('guest') == attempt
            trace.rename(work / f'player-{attempt}.trace')

        activate(ui.window)
        ui.edit_query('synthetic')
        ui.click(*catalog.rows('catalog-controls')[0][2:4])
        card = catalog.until(lambda: next((row for row in catalog.rows('catalog-card')
                                           if row[0] == VIDEO_ID), None))
        ui.click(*card[3:5])
        detail = catalog.until(lambda: next(iter(catalog.rows('catalog-detail')), None))
        # The detail play button fits its label. Use its actual new center to
        # activate the longer retry action, then check its original size returns.
        original = int(detail[3])
        hwnd, close = open_player(1)
        player.until(lambda: player.rows('service-watch-failure') or None)
        catalog.until(lambda: int(catalog.rows('catalog-detail')[-1][3]) > original or None)
        retry = int(catalog.rows('catalog-detail')[-1][3])
        assert not pairs and not player.rows('mf-frame') and not read_history(work)
        desk.click(hwnd, *close)
        returned(1)
        assert int(catalog.rows('catalog-detail')[-1][3]) == retry
        print(f'403 returned to detail, play center {original} -> retry {retry}, no grant or visit', flush=True)

        refusals.clear()
        hwnd, _ = open_player(2)
        at = player.until(lambda: player.clock(lambda t, paused, seeking, ended: t > .55 and not paused))
        player.until(lambda: player.rows('mf-frame') or None)
        check_fullscreen(desk, hwnd, player)
        catalog.until(lambda: len(catalog.rows('catalog-history-recorded')) == 1 or None)
        desk.post(hwnd, 0x0010)
        returned(2)
        assert int(catalog.rows('catalog-detail')[-1][3]) == original
        visits = read_history(work)
        assert len(visits) == 1 and visits[0]['video_id'] == VIDEO_ID
        print(f'Retry reached HLS at {at:.3f}s, Esc restored window, close left original play action', flush=True)

        gate.clear()
        try:
            hwnd, close = open_player(3)
            catalog.until(lambda: requests.count('guest') == 3 or None)
            assert not player.rows('mf-frame') and not player.rows('service-watch-failure')
            desk.click(hwnd, *close)
            returned(3)
        finally:
            gate.set()
        assert int(catalog.rows('catalog-detail')[-1][3]) == original
        assert read_history(work) == visits
        assert len(catalog.rows('catalog-history-recorded')) == 1
        print('User closed while preparing, no retry label or extra visit', flush=True)


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    for name in ('app', 'font', 'ffmpeg', 'work'):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    generated = args.work / 'media'
    generated.mkdir(parents=True)
    exercise(args.app, args.font, media(args.ffmpeg.resolve(), generated.resolve()), args.work)
