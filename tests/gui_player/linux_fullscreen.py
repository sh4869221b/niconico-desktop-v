"""Observe fullscreen and restoration on a private window-managed X11 display."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from xvfb_harness import close_window, display


def until(check):
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        result = check()
        if result:
            return result
        time.sleep(.05)
    raise AssertionError('window state did not settle')


def run(work, screen, app, font):
    env = dict(os.environ, DISPLAY=screen, HOME=str(work), XDG_CONFIG_HOME=str(work / 'config'),
               XDG_DATA_HOME=str(work / 'data'), XDG_CACHE_HOME=str(work / 'cache'),
               NICONICO_UI_FONT=font, NICO_MF_TEST_TRACE=str(work / 'trace'),
               LIBGL_ALWAYS_SOFTWARE='1', LP_NUM_THREADS='2')
    env.pop('DBUS_SESSION_BUS_ADDRESS', None)
    wm = ['openbox'] if shutil.which('openbox') else ['dbus-run-session', '--', 'xfwm4', '--compositor=off']

    def command(*args):
        return subprocess.check_output(args, env=env, text=True, timeout=10).strip()

    with (work / 'x11.log').open('wb') as log:
        manager = subprocess.Popen(wm, env=env, stdout=log, stderr=log)
        player = None
        try:
            until(lambda: 'window id' in command('xprop', '-root', '_NET_SUPPORTING_WM_CHECK'))
            player = subprocess.Popen([app, '--gui-preview'], env=env, stdout=log, stderr=log)
            wid = command('xdotool', 'search', '--sync', '--onlyvisible', '--name', 'Media Foundation').splitlines()[0]
            command('xdotool', 'windowactivate', '--sync', wid)

            def geometry():
                values = command('xdotool', 'getwindowgeometry', '--shell', wid).splitlines()
                return dict(line.split('=', 1) for line in values)

            def full():
                return '_NET_WM_STATE_FULLSCREEN' in command('xprop', '-id', wid, '_NET_WM_STATE')

            def control():
                trace = work / 'trace'
                if trace.exists():
                    return next((row.split()[1:] for row in trace.read_text().splitlines()
                                 if row.startswith('mf-fullscreen-control ')), None)

            xy = until(control)
            before = geometry()

            def ng(expected):
                rows = [row.split()[1:] for row in (work / 'trace').read_text().splitlines()
                        if row.startswith('mf-ng ')]
                if rows and list(map(int, rows[-1][:4])) == expected:
                    if int(rows[-1][4]) < int(before['WIDTH']):
                        return rows[-1][4:]

            def click(xy):
                command('xdotool', 'mousemove', '--window', wid, *xy, 'click', '1')

            actions = until(lambda: ng([0, 0, -1, 60]))
            click(actions[2:4])
            click(actions[4:6])
            until(lambda: ng([0, 1, -1, 48]))
            click(actions[:2])
            manage = until(lambda: ng([1, 1, -1, 48]))
            command('xdotool', 'key', 'Home')
            until(lambda: ng([1, 1, 0, 48]))
            command('xdotool', 'key', 'Tab', 'space')
            until(lambda: ng([1, 0, -1, 60]))
            click(manage[:2])
            until(lambda: ng([0, 0, -1, 60]))
            print('NG management: selected a synthetic author, keyboard selection, list 60 -> 48 -> 60')
            command('xdotool', 'mousemove', '--window', wid, *xy, 'click', '1')
            until(lambda: full() and geometry()['WIDTH'] == '1280' and geometry()['HEIGHT'] == '800')
            command('xdotool', 'key', 'Escape')
            until(lambda: not full() and geometry() == before)
            command('xdotool', 'key', 'F11')
            until(lambda: full() and geometry()['WIDTH'] == '1280')
            command('xdotool', 'key', 'F11')
            until(lambda: not full() and geometry() == before)

            close_window(screen, wid)
            assert player.wait(timeout=8) == 0
            print('Fullscreen: button, Esc and F11 twice, native X11 state and geometry restored')
        except Exception:
            print((work / 'x11.log').read_text(errors='replace')[-1100:])
            if (work / 'trace').exists():
                print((work / 'trace').read_text()[-1200:])
            raise
        finally:
            for proc in (player, manager):
                if proc is not None and proc.poll() is None:
                    proc.terminate()
                    proc.wait(timeout=5)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as directory, display(Path(directory)) as screen:
        run(Path(directory), screen, *sys.argv[1:])
