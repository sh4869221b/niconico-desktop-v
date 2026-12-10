"""Observe the official GUI's synthetic RGBA texture and Japanese overlay under Xvfb."""

from argparse import ArgumentParser
import os
from pathlib import Path
import subprocess
import tempfile
import time

from PIL import ImageGrab


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('font', type=Path)
    parser.add_argument('--image', type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='nico-gui-texture-') as raw:
        directory = Path(raw)
        trace = directory / 'view.trace'
        with (directory / 'view.log').open('w+') as log:
            server = subprocess.Popen(
                ['Xvfb', '-displayfd', '1', '-screen', '0', '1280x900x24', '-nolisten', 'tcp'],
                stdout=subprocess.PIPE, stderr=log, text=True,
            )
            app = None
            try:
                display = server.stdout.readline().strip()
                assert display.isdecimal(), display
                env = dict(os.environ, DISPLAY=f':{display}', LIBGL_ALWAYS_SOFTWARE='1',
                           NICO_MF_TEST_TRACE=str(trace), NICONICO_UI_FONT=str(args.font.resolve()),
                           XDG_DATA_HOME=str(directory / 'data'), LP_NUM_THREADS='2')
                app = subprocess.Popen([args.app.resolve(), '--gui-preview'], env=env,
                                       stdout=log, stderr=log)
                wid = subprocess.check_output(
                    ['xdotool', 'search', '--sync', '--onlyvisible', '--name', 'Media Foundation'],
                    env=env, text=True, timeout=10,
                ).splitlines()[0]
                subprocess.run(['xdotool', 'windowmove', wid, '20', '20', 'mousemove', '100', '100'],
                               env=env, check=True, timeout=4)
                until = time.monotonic() + 8
                while time.monotonic() < until and app.poll() is None:
                    image = ImageGrab.grab(xdisplay=env['DISPLAY']).convert('RGB')
                    region = image.crop((55, 200, 710, 510))
                    colors = region.getcolors(region.width * region.height)
                    gradient = sum(count for count, (_, _, b) in colors if 175 <= b <= 185)
                    overlay = sum(count for count, (r, g, b) in colors if r >= 240 and g >= 240 and b <= 10)
                    if gradient >= 25_000 and overlay >= 20:
                        rows = trace.read_text(encoding='utf-8').splitlines()
                        assert 'mf-cjk Noto Sans CJK JP' in rows
                        controls = next((i for i, row in enumerate(rows)
                                         if row.startswith('mf-controls ')), None)
                        if controls is None:
                            time.sleep(.1)
                            continue
                        assert rows.index('mf-gui-first-layout') < controls
                        if args.image:
                            image.save(args.image)
                        print(f'Linux OpenGL: {gradient} texture pixels, {overlay} yellow overlay pixels')
                        return
                    time.sleep(.1)
                raise AssertionError(f'texture or overlay not observed, app exit={app.poll()}')
            except (AssertionError, subprocess.SubprocessError):
                log.seek(0)
                print(log.read())
                raise
            finally:
                if app is not None and app.poll() is None:
                    app.terminate()
                    app.wait(timeout=8)
                if server.poll() is None:
                    server.terminate()
                    server.wait(timeout=8)


if __name__ == '__main__':
    main()
