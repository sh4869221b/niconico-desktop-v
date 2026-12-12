"""Hosted desktop only. Compare the GUI state to native MF volume on session creation."""

import os
from pathlib import Path
import subprocess
import sys

from windows_mf_gui import Probe
from windows_presentation import Desktop


def levels(path):
    return [(phase, float(value)) for phase, value in
            (line.split() for line in path.read_text().splitlines())] if path.exists() else []


def main(folder):
    desktop = Desktop()
    trace = folder / 'local-volume.trace'
    native = folder / 'native-volume.trace'
    trace.unlink(missing_ok=True)
    native.unlink(missing_ok=True)
    env = dict(os.environ, NICO_MF_TEST_TRACE=str(trace), NICO_MF_VOLUME_TRACE=str(native),
               FONTCONFIG_FILE=str(folder / 'fonts.conf'), FONTCONFIG_PATH=str(folder))
    process = subprocess.Popen([folder / 'NiconicoDesktopV-GUI.exe', '--local-video',
                                folder / 'tone.mp4'], env=env)
    probe = Probe(trace, process)
    hwnd = None
    try:
        hwnd = probe.until(lambda: desktop.window(process))
        controls = probe.until(lambda: next(iter(probe.rows('mf-controls')), None))
        _, _, ox, oy, px, py, sx, sy, *_ = map(int, controls[:-1])
        vx, vy, vw, mx, my = map(int, probe.rows('mf-audio-controls')[-1])
        expected = []

        def opened(action, level):
            expected.extend([('source', level), ('ready', level)])
            probe.until(lambda: len(levels(native)) >= len(expected) or None)
            rows = levels(native)
            print(f'{action} expected={level:.3f} native={rows[-2:]}', flush=True)
            assert len(rows) == len(expected)
            probe.until(lambda: probe.clock(lambda t, paused, seeking, ended:
                                            t > .25 and not paused and not seeking and not ended))

        def replay():
            stops = len(probe.rows('mf-stopped'))
            desktop.click(hwnd, sx, sy)
            probe.until(lambda: len(probe.rows('mf-stopped')) > stops or None)
            desktop.click(hwnd, px, py)

        opened('startup', .75)
        desktop.click(hwnd, mx, my)
        probe.until(lambda: probe.rows('mf-mute') == [['1', '0.00']] or None)
        desktop.click(hwnd, ox, oy)
        opened('muted Open', 0)
        replay()
        opened('muted replay', 0)
        desktop.click(hwnd, vx + int(vw * .35), vy)
        probe.until(lambda: probe.rows('mf-volume') or None)
        level = float(probe.rows('mf-volume')[-1][0])
        assert .15 < level < .55
        desktop.click(hwnd, mx, my)
        probe.until(lambda: probe.rows('mf-mute')[-1] == ['0', f'{level:.2f}'] or None)
        desktop.click(hwnd, ox, oy)
        opened('volume Open', level)
        replay()
        opened('volume replay', level)
        for (phase, actual), (want_phase, want) in zip(levels(native), expected):
            assert phase == want_phase and abs(actual - want) < .006, (phase, actual, want)
    finally:
        if hwnd and process.poll() is None:
            desktop.post(hwnd, 0x0010)
        try:
            assert process.wait(timeout=6) == 0
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
            raise


if __name__ == '__main__':
    main(Path(sys.argv[1]).resolve())
