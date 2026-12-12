"""Hosted, synthetic A/B for catalog focus handoff. No real input or service."""
from argparse import ArgumentParser
import os
from pathlib import Path
from threading import Event
from time import monotonic
from unittest.mock import patch

import windows_watch_stream_gui as watch


class DroppedWhileUnfocused(Exception):
    """Only raised after the ordered focus sentinel and all negative assertions."""


guarded_click = watch.reopen_thumbnail


def run_case(args, files, mode, folder):
    immediate = mode.endswith('immediate')
    controlled = mode.startswith('ordered')
    folder.mkdir()
    with watch.upstream(files, catalog=True, watch_gate=(gate := Event())) as (port, requests, pairs):
        def reopen(desk, catalog, hwnd, x, y, expected, video):
            assert expected == 2 and video == watch.VIDEO_ID
            rows = catalog.rows
            observe = lambda: rows('catalog-focus')[-1:]
            focused = lambda: desk.user.GetForegroundWindow() == hwnd and observe() == [['1']]
            assert rows('gui-child-closed') == [['3', '0']]
            assert requests.count('guest') == len(pairs) == 3
            before = (desk.user.GetForegroundWindow() == hwnd, observe())
            focus_checks = 0
            if controlled:
                # Simulate the ordering of focus notifications, not an OS focus steal.
                # Send to the synthetic catalog HWND only, after closing its first child.
                desk.user.SetForegroundWindow(hwnd)
                catalog.until(lambda: focused() or None)
                desk.post(hwnd, 0x0008)  # WM_KILLFOCUS
                catalog.until(lambda: observe() == [['0']] or None)
                assert desk.user.GetForegroundWindow() == hwnd

            def read_and_release(label):
                nonlocal focus_checks
                result = rows(label)
                if controlled and label == 'catalog-focus' and not focus_checks:
                    # Deliver the pending WM_SETFOCUS only after the guarded arm
                    # has observed the not-ready state. No delay or click retry.
                    assert result[-1:] == [['0']]
                    focus_checks += 1
                    desk.post(hwnd, 0x0007)
                return result

            start = monotonic()
            clicks = []
            click = desk.click

            def post_click(target, tx, ty):
                click(target, tx, ty)
                clicks.append(round((monotonic() - start) * 1000, 2))

            try:
                with patch.object(desk, 'click', post_click):
                    if immediate:
                        desk.user.SetForegroundWindow(hwnd)
                        desk.click(hwnd, x, y)
                        if controlled:
                            # A queued focus event is an acknowledgement that
                            # the earlier mouse messages left the message loop.
                            desk.post(hwnd, 0x0007)
                            catalog.until(lambda: observe() == [['1']] or None)
                            assert len(rows('catalog-play')) == len(rows('gui-child')) == 1
                            assert requests.count('guest') == len(pairs) == 3
                            assert len(clicks) == 1
                            raise DroppedWhileUnfocused
                        catalog.until(lambda: watch.has_rows(catalog, 'gui-child', 2))
                        assert rows('catalog-play')[-1] == ['thumbnail', video]
                    else:
                        with patch.object(catalog, 'rows', read_and_release):
                            guarded_click(desk, catalog, hwnd, x, y, expected, video)
                        if controlled:
                            assert focus_checks == 1
                    assert len(clicks) == 1
                    assert len(rows('catalog-play')) == len(rows('gui-child')) == 2
            finally:
                print(f'{folder.name} before=(foreground,focus){before} click_ms={clicks} '
                      f'observed_ms={(monotonic()-start)*1000:.2f} focus={rows("catalog-focus")[-5:]} '
                      f'plays={len(rows("catalog-play"))} children={len(rows("gui-child"))} '
                      f'guest_requests={requests.count("guest")}', flush=True)

        with patch.object(watch, 'reopen_thumbnail', reopen):
            try:
                watch.exercise(args.app, args.font, folder, port, requests, pairs, watch_gate=gate)
            except DroppedWhileUnfocused:
                assert controlled and immediate
                print('NEGATIVE CONTROL: no second dispatch, launch or grant before focus', flush=True)
                return
        assert not (controlled and immediate)
        assert requests.count('guest') == len(pairs) == 4
        print(f'{folder.name} PASS fresh playback and history, four grants including both switches',
              flush=True)


def main():
    parser = ArgumentParser(description=__doc__)
    for name in ('app', 'font', 'ffmpeg', 'work'):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    assert os.environ.get('GITHUB_ACTIONS') == 'true' and os.environ.get('CHECK_MF_START_VOLUME') == '1'
    media = args.work / 'media'
    media.mkdir(parents=True)
    files = watch.media(args.ffmpeg.resolve(), media.resolve())
    modes = ['ordered-immediate', 'ordered-guarded',
             'immediate', 'guarded', 'guarded', 'immediate', 'immediate', 'guarded']
    failed = []
    for index, mode in enumerate(modes):
        folder = args.work / f'{index}-{mode}'
        try:
            run_case(args, files, mode, folder)
        except Exception:
            import traceback
            traceback.print_exc()
            failed.append(folder.name)
    assert not failed, failed


if __name__ == '__main__':
    main()
