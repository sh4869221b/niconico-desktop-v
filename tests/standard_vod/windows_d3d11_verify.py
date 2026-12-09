"""Verify the D3D11 transform and real-time playback on the composed Windows desktop."""

from argparse import ArgumentParser
from collections import Counter
import ctypes as c
from ctypes import wintypes as w
import hashlib
import json
from pathlib import Path
import subprocess
import time

from windows_presentation import Desktop, Screen, Trace, generate, play, probe_window, wait
from windows_presentation_compare import fixture_digest, report

NEGATIVE = '0.5.3-unpatched'
VARIANTS = ('0.5.2', '0.5.3-cache', '0.5.3-no-cache')
PATTERN = (
    (20, 20, 0xFF00FF), (20, 136, 0x000000),
    (64, 72, 0x0000FF), (128, 72, 0x00FF00),
    (64, 120, 0xFF0000), (128, 120, 0xFFFFFF),
    (212, 72, 0x00FF00), (276, 72, 0x0000FF),
    (212, 120, 0xFFFFFF), (276, 120, 0xFF0000),
)


def observe_pattern(desktop, binary, root, *, negative):
    process = subprocess.Popen([binary], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    window = None
    samples = Counter()
    first_sample = None
    screen = Screen(desktop, 344, 192)
    try:
        window = wait(process, Trace(root / 'unused'), lambda: desktop.window(process), 12)
        assert window, f'pattern window unavailable (exit={process.poll()})'
        desktop.user.SetForegroundWindow(window)
        assert screen.original, 'desktop capture unavailable'
        until = time.monotonic() + (2 if negative else 6)
        expected = tuple(color for _, _, color in PATTERN)
        while time.monotonic() < until and process.poll() is None:
            pos = w.POINT(0, 0)
            rect = w.RECT()
            if (desktop.user.GetForegroundWindow() == window
                    and desktop.user.ClientToScreen(window, c.byref(pos))
                    and desktop.user.GetClientRect(window, c.byref(rect))):
                assert (rect.right, rect.bottom) == (344, 192), 'unexpected test window dimensions'
                if desktop.gdi.BitBlt(screen.mem, 0, 0, 344, 192, screen.dc, pos.x, pos.y, 0x00CC0020):
                    values = tuple(desktop.gdi.GetPixel(screen.mem, x, y) for x, y, _ in PATTERN)
                    if 0xFFFFFFFF not in values:
                        if first_sample is None:
                            first_sample = values
                        samples[values] += 1
                        if not negative and samples[expected] >= 3:
                            break
            time.sleep(.03)
        result = {
            'pattern_valid_samples': samples[expected],
            'pattern_screen_samples': sum(samples.values()),
            'pattern_first_rgb': [rgb_string(color) for color in first_sample] if first_sample else [],
            'pattern_white_samples': samples[(0xFFFFFF,) * len(PATTERN)],
            'pattern_expected_rgb': [rgb_string(color) for color in expected],
            'pattern_typical_rgb': [rgb_string(color) for color in samples.most_common(1)[0][0]]
            if samples else [],
        }
    finally:
        screen.close()
        if window and process.poll() is None:
            desktop.post(window, 0x0010)
        try:
            result_code = process.wait(timeout=6)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=6)
            raise
    return dict(result, pattern_exit=result_code)


def rgb_string(color):
    return f'{color & 0xff:02x}{(color >> 8) & 0xff:02x}{(color >> 16) & 0xff:02x}'


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    parser.add_argument('--single', action='store_true', help='check only the patched V 0.5.3 build once per rate')
    parser.add_argument('--diagnose-first-pattern', action='store_true',
                        help='report one diagnostic retry without clearing a first-attempt failure')
    args = parser.parse_args()
    root = args.root.resolve()
    font = root / 'NotoSansCJKjp-Regular.otf'
    desktop = Desktop()

    variants = ('0.5.3-cache',) if args.single else VARIANTS
    patterns = variants if args.single else (NEGATIVE, *VARIANTS[1:])
    failed = False
    for variant in patterns:
        binary = root / variant / 'D3D11Pattern.exe'
        negative = variant == NEGATIVE
        def attempt(number):
            try:
                result = observe_pattern(desktop, binary, root, negative=negative)
                passed = (result['pattern_valid_samples'] == 0 if negative
                          else result['pattern_valid_samples'] >= 3)
                passed &= result['pattern_screen_samples'] >= 3 and result['pattern_exit'] == 0
            except (AssertionError, OSError, subprocess.TimeoutExpired) as err:
                if not args.diagnose_first_pattern:
                    raise
                result, passed = {'pattern_error': str(err)}, False
            report(dict(variant=variant, pattern_attempt=number, pattern_passed=passed, **result))
            return passed

        passed = attempt(1)
        failed |= not passed
        if not passed and args.diagnose_first_pattern:
            attempt(2)

    for variant in variants:
        binary = root / variant / 'NiconicoDesktopV.exe'
        result = probe_window(desktop, binary, font, root)
        report(dict(variant=variant, **result))
        failed |= not result['ordinary_window_found'] or result['exit_code'] != 0

    for fps in (25, 30):
        fixture = root / f'fixture-{fps}'
        generate(fixture, fps)
        hashes = fixture_digest(fixture)
        digest = hashlib.sha256(json.dumps(hashes, sort_keys=True).encode()).hexdigest()
        report(dict(fps=fps, fixture_sha256=digest, fixture_files=len(hashes)))
        master = fixture / 'master.m3u8'
        first = variants if fps == 25 else variants[::-1]
        orders = (first,) if args.single else (first, first[::-1])
        for trial, order in enumerate(orders, 1):
            for variant in order:
                binary = root / variant / 'NiconicoDesktopV.exe'
                folder = root / f'{variant}-{fps}-{trial}'
                try:
                    result = play(desktop, binary, font, master, folder, fps,
                                  software=True, capture_paused_palette=False)
                except (AssertionError, OSError, subprocess.TimeoutExpired) as err:
                    result = dict(fps=fps, result='probe-error', detail=str(err))
                zero = result['result'] == 'complete' and result['desktop_observed_pictures_lower_bound'] == 0
                if zero:
                    result['result'] = 'no-desktop-frames'
                report(dict(variant=variant, trial=trial, **result))
                failed |= result['result'] != 'complete'
        assert fixture_digest(fixture) == hashes, 'comparison material changed during playback'

    master = root / 'fixture-25' / 'master.m3u8'
    for variant in (() if args.single else VARIANTS[:2]):
        binary = root / variant / 'NiconicoDesktopV.exe'
        try:
            result = play(desktop, binary, font, master, root / f'wasapi-{variant}',
                          25, software=False, capture_paused_palette=False)
        except (AssertionError, OSError, subprocess.TimeoutExpired) as err:
            result = dict(result='probe-error', detail=str(err))
        report(dict(variant=variant, probe='WASAPI', **result))
    raise SystemExit(int(failed))


if __name__ == '__main__':
    main()
