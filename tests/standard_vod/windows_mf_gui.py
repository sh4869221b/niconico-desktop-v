"""Exercise Media Foundation through the actual --local-video GUI with synthetic MP4."""

from argparse import ArgumentParser
import ctypes as c
from ctypes import wintypes as w
import json
import os
from pathlib import Path
import subprocess
import time

from windows_presentation import Desktop, Screen


class Probe:
    def __init__(self, logfile, process):
        self.logfile = logfile
        self.process = process

    def rows(self, prefix):
        if not self.logfile.exists():
            return []
        return [line.split()[1:] for line in self.logfile.read_text(encoding='utf-8', errors='replace').splitlines()
                if line.startswith(prefix + ' ')]

    def until(self, condition, limit=12):
        deadline = time.monotonic() + limit
        while time.monotonic() < deadline and self.process.poll() is None:
            value = condition()
            if value is not None:
                return value
            time.sleep(.03)
        raise AssertionError(f'process exit={self.process.poll()} state={self.rows("mf-state")[-4:]} '
                             f'path edits={self.rows("mf-path-edit")[-4:]}')

    def clock(self, test):
        rows = self.rows('mf-clock')
        if rows and len(rows[-1]) == 7:
            state = rows[-1]
            if test(float(state[0]), int(state[3]), int(state[4]), int(state[5])):
                assert abs(float(state[0]) * 1000 - float(state[6])) < 1.1, state
                return float(state[0])
        return None


def check_fullscreen(desktop, hwnd, probe, button=False):
    def dimensions():
        rect = w.RECT()
        assert desktop.user.GetClientRect(hwnd, c.byref(rect))
        return rect.right, rect.bottom

    original = dimensions()
    monitor = (desktop.user.GetSystemMetrics(0), desktop.user.GetSystemMetrics(1))
    assert original != monitor
    if button:
        x, y = map(int, probe.rows('mf-fullscreen-control')[-1])
        desktop.click(hwnd, x, y)
    else:
        desktop.post(hwnd, 0x0100, 0x7a, 0x00570001)  # F11
        desktop.post(hwnd, 0x0101, 0x7a, 0xc0570001)
    probe.until(lambda: dimensions() == monitor and probe.rows('mf-fullscreen') == [['1']] or None)
    desktop.post(hwnd, 0x0100, 27, 0x00010001)
    desktop.post(hwnd, 0x0101, 27, 0xc0010001)
    probe.until(lambda: dimensions() == original and probe.rows('mf-fullscreen') == [['1'], ['0']] or None)
    print(f'Fullscreen {original} -> {monitor} -> {original}, Esc restored player', flush=True)


def choose_speed(desktop, hwnd, probe, steps, expected):
    x, y = map(int, probe.rows('mf-rate-control')[-1])
    previous = len(probe.rows('mf-rate'))
    desktop.click(hwnd, x, y)
    # Select opens with the first option highlighted. Explicitly reach the top
    # so the same interaction works after a prior selection.
    for virtual, scan in [(38, 0x148)] * 7 + [(40, 0x150)] * steps + [(13, 0x1c)]:
        value = (scan << 16) | 1
        desktop.post(hwnd, 0x0100, virtual, value)
        desktop.post(hwnd, 0x0101, virtual, 0xc0000000 | value)
    probe.until(lambda: len(probe.rows('mf-rate')) > previous or None, 3)
    assert probe.rows('mf-rate')[-1] == [str(steps), expected]


def check_remaining_speeds(desktop, hwnd, probe, play, seek):
    # Keep the original 1.5x paused-seek case separate. Rewind between rates
    # to keep this eight-second generated MP4 away from either endpoint.
    for index in (0, 1, 3, 5, 6, 2):
        speed = .5 + .25 * index
        desktop.click(hwnd, *play)
        probe.until(lambda: probe.clock(lambda at, paused, seeking, ended:
                                         paused and not seeking and not ended and at > .8))
        desktop.click(hwnd, *seek)
        position = probe.until(lambda: probe.clock(lambda at, paused, seeking, ended:
                                                    paused and not seeking and at < .65))
        choose_speed(desktop, hwnd, probe, index, f'{speed:.2f}')
        frames = len(probe.rows('mf-frame'))
        desktop.click(hwnd, *play)
        at = probe.until(lambda: probe.clock(lambda t, paused, seeking, ended:
                                              not paused and not seeking and t > position + .3))
        start = time.monotonic()
        time.sleep(1.4)
        current = probe.clock(lambda t, paused, seeking, ended: not paused and not seeking and not ended)
        measured = (current - at) / (time.monotonic() - start)
        assert abs(measured - speed) < .16, (speed, measured)
        assert len(probe.rows('mf-frame')) >= frames + 3
        print(f'MF requested {speed:g}x, measured {measured:.3f} media seconds per second', flush=True)


def region_colors(desktop, hwnd, x, y):
    at = w.POINT(x - 110, y - 70)
    if not desktop.user.ClientToScreen(hwnd, c.byref(at)):
        return 0
    screen = Screen(desktop, 220, 140)
    try:
        if not desktop.gdi.BitBlt(screen.mem, 0, 0, 220, 140, screen.dc, at.x, at.y, 0x00CC0020):
            return 0
        return len({desktop.gdi.GetPixel(screen.mem, col, row) & 0xffffff
                    for col in range(15, 220, 25) for row in range(15, 140, 20)})
    finally:
        screen.close()


def overlay_pixels(desktop, hwnd, viewport):
    x, y, width, height = map(int, viewport)
    video_height = min(height, width * 9 // 16)
    # The fixture's top 64 rows are black. The top fixed comments are yellow.
    at = w.POINT(x + width // 2 - 95, y + (height - video_height) // 2)
    if not desktop.user.ClientToScreen(hwnd, c.byref(at)):
        return None
    screen = Screen(desktop, 190, 54)
    try:
        if not desktop.gdi.BitBlt(screen.mem, 0, 0, 190, 54, screen.dc, at.x, at.y, 0x00CC0020):
            return None
        yellow = 0
        for row in range(0, 54, 2):
            for col in range(0, 190, 2):
                pixel = desktop.gdi.GetPixel(screen.mem, col, row)
                if pixel & 255 > 220 and (pixel >> 8) & 255 > 220 and (pixel >> 16) & 255 < 28:
                    yellow += 1
        return yellow if yellow >= 8 else None
    finally:
        screen.close()


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('font', type=Path)
    parser.add_argument('fixture', type=Path)
    parser.add_argument('--audio', action='store_true')
    parser.add_argument('--gui-player', action='store_true')
    parser.add_argument('--gui-keyboard', action='store_true',
                        help='Open the file using Unicode character events and Enter')
    args = parser.parse_args()
    if args.gui_keyboard and not args.gui_player:
        parser.error('--gui-keyboard requires --gui-player')
    desktop = Desktop()
    log = args.fixture.with_suffix('.trace')
    log.unlink(missing_ok=True)
    env = dict(os.environ, NICONICO_UI_FONT=str(args.font), NICO_MF_TEST_TRACE=str(log))
    with args.fixture.with_suffix('.log').open('wb') as output:
        command = [args.app, '--local-video']
        if args.gui_player and not args.gui_keyboard:
            command.append(args.fixture)
        proc = subprocess.Popen(command, env=env, stdout=output,
                                stderr=subprocess.STDOUT)
        check = Probe(log, proc)
        hwnd = None
        try:
            hwnd = check.until(lambda: desktop.window(proc))
            desktop.user.SetForegroundWindow(hwnd)
            controls = check.until(lambda: next(iter(check.rows('mf-controls')), None))
            assert float(controls[-1]) == 1, controls
            path_x, path_y, open_x, open_y, play_x, play_y, stop_x, stop_y, rx, ry, rw, vx, vy = map(
                int, controls[:-1])
            if args.gui_keyboard:
                desktop.click(hwnd, path_x, path_y)
                path = str(args.fixture)
                for ch in path + '日本語':
                    desktop.post(hwnd, 0x0102, ord(ch), 1)
                desktop.post(hwnd, 0x0100, 13, 0x001c0001)  # Enter scancode
                check.until(lambda: True if check.rows('mf-open-request') == [[str(len(path) + 3)]] else None, 2)
                check.until(lambda: True if any('相対参照に限定' in ' '.join(row)
                                                for row in check.rows('mf-state')) else None, 2)
                for _ in range(3):
                    desktop.post(hwnd, 0x0100, 8, 0x000e0001)  # Backspace scancode
                desktop.post(hwnd, 0x0100, 13, 0x001c0001)
                requests = [[str(len(path) + 3)], [str(len(path))]]
                check.until(lambda: True if check.rows('mf-open-request') == requests else None, 2)
            elif not args.gui_player:
                desktop.click(hwnd, path_x, path_y)
                for ch in str(args.fixture):
                    desktop.post(hwnd, 0x0102, ord(ch), 1)
                desktop.click(hwnd, open_x, open_y)
            check.until(lambda: check.clock(lambda at, paused, seeking, ended: at >= .7 and not paused))
            assert check.rows('mf-frame'), check.rows('mf-state')[-4:]
            japanese_overlay_pixels = None
            if args.gui_player:
                fonts = check.rows('mf-cjk')
                assert any('Noto Sans CJK JP' in ' '.join(row) for row in fonts), fonts
                overlays = check.rows('mf-overlay')
                assert any(0 < int(row[1]) <= 20 for row in overlays), overlays
                viewport = check.rows('mf-viewport')[-1]
                japanese_overlay_pixels = check.until(lambda: overlay_pixels(desktop, hwnd, viewport), 3)
            colors = check.until(lambda: n if (n := region_colors(desktop, hwnd, vx, vy)) >= 5 else None, 2)
            desktop.click(hwnd, play_x, play_y)
            pause = check.until(lambda: check.clock(lambda at, paused, seeking, ended: paused and not ended))
            if args.gui_player:
                check_fullscreen(desktop, hwnd, check, button=not args.gui_keyboard)
                choose_speed(desktop, hwnd, check, 4, '1.50')
            time.sleep(.25)
            assert abs(check.clock(lambda *_: True) - pause) < .08
            desktop.click(hwnd, rx + int(rw * .60), ry)
            sought = check.until(lambda: check.clock(lambda at, paused, seeking, ended: 4 < at < 6 and paused and not seeking))
            desktop.click(hwnd, play_x, play_y)
            at = check.until(lambda: check.clock(lambda at, paused, seeking, ended: at >= sought + .3 and not paused))
            if args.gui_player:
                start = time.monotonic()
                time.sleep(.8)
                current = check.clock(lambda t, paused, seeking, ended: not paused and not seeking)
                measured = (current - at) / (time.monotonic() - start)
                assert 1.23 < measured < 1.78, measured
                print(f'MF requested 1.5x, measured {measured:.3f} media seconds per second', flush=True)
                if args.gui_keyboard:
                    choose_speed(desktop, hwnd, check, 2, '1.00')
                else:
                    check_remaining_speeds(desktop, hwnd, check, (play_x, play_y),
                                           (rx + int(rw * .05), ry))
            desktop.click(hwnd, stop_x, stop_y)
            stopped = check.until(lambda: next(iter(check.rows('mf-stopped')), None))
            assert stopped == ['0'], stopped
            desktop.click(hwnd, play_x, play_y)
            restarted = check.until(lambda: check.clock(lambda at, paused, seeking, ended: .05 <= at < 1 and not paused))
            end = check.until(lambda: check.clock(lambda at, paused, seeking, ended: ended), 12)
            frames = [row for row in check.rows('mf-frame') if len(row) == 4]
            assert len(frames) >= 60 and all(int(row[2]) == int(args.audio) for row in frames)
            startup = 'path-field'
            if args.gui_player:
                startup = 'unicode-char-and-enter' if args.gui_keyboard else 'positional-path'
            print(json.dumps(dict(backend='media-foundation', source=args.fixture.name, colors=colors,
                                  startup=startup,
                                  frame_transfers=len(frames), paused_seconds=pause, sought_seconds=sought,
                                  stop_comment_ms=int(stopped[0]), restarted_seconds=restarted, end_seconds=end,
                                  japanese_overlay_pixels=japanese_overlay_pixels,
                                  audio_track=args.audio, warp=bool(int(frames[0][3])),
                                  comment_clock='matched Media Foundation position')), flush=True)
        except (AssertionError, OSError, TypeError):
            if log.exists():
                tail = log.read_text(encoding='utf-8', errors='replace')[-4800:]
                print(tail.encode('ascii', 'backslashreplace').decode('ascii'), flush=True)
            raise
        finally:
            if hwnd and proc.poll() is None:
                desktop.post(hwnd, 0x0010)
            try:
                code = proc.wait(timeout=8)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=5)
                raise
        assert code == 0, code


if __name__ == '__main__':
    main()
