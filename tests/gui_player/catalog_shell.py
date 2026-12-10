"""Drive the opt-in settings and persisted saved searches without credentials."""

from argparse import ArgumentParser
from contextlib import contextmanager, nullcontext
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

tests = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(tests), str(tests / 'standard_vod')]
from windows_mf_gui import Probe
from windows_presentation import Desktop
from windows_watch_gui import upstream
from xvfb_harness import close_window, display


class Controls:
    def __init__(self, probe, env, screen, process):
        self.probe = probe
        self.env = env
        self.screen = screen
        if screen is None:
            self.desktop = Desktop()
            self.window = probe.until(lambda: self.desktop.window(process))
            self.desktop.user.SetForegroundWindow(self.window)
        else:
            self.window = self.xdo('search', '--sync', '--onlyvisible', '--name',
                                   '^Niconico Desktop V$').splitlines()[0]
            self.xdo('windowfocus', self.window)

    def xdo(self, *args):
        return subprocess.check_output(['xdotool', *args], env=self.env, text=True, timeout=8)

    def click(self, x, y):
        if self.screen is None:
            self.desktop.click(self.window, int(x), int(y))
        else:
            self.xdo('mousemove', '--window', self.window, str(x), str(y), 'click', '1')

    def button(self, name):
        row = self.probe.until(lambda: next((r for r in reversed(
            self.probe.rows('catalog-shell-control')) if r[0] == 'catalog-' + name), None))
        self.click(*row[1:3])

    def edit_query(self, query):
        coords = self.probe.until(lambda: next(iter(self.probe.rows('catalog-controls')), None))
        self.click(*coords[:2])
        self.type_text(query)

    def type_text(self, text):
        if self.screen is None:
            for ch in text:
                self.desktop.post(self.window, 0x0102, ord(ch), 1)
        else:
            self.xdo('type', '--clearmodifiers', text)

    def key(self, name):
        if self.screen is None:
            vk, scan = {'Escape': (27, 0x01), 'Down': (40, 0x150), 'Return': (13, 0x1c)}[name]
            self.desktop.post(self.window, 0x0100, vk, scan << 16 | 1)
            self.desktop.post(self.window, 0x0101, vk, 0xc0000000 | scan << 16 | 1)
        else:
            self.xdo('key', name)

    def close(self):
        if self.screen is None:
            self.desktop.post(self.window, 0x0010)
        else:
            close_window(self.screen, self.window)


@contextmanager
def session(app, font, port, work, screen, name):
    log = work / f'{name}.log'
    trace = work / f'{name}.trace'
    env = dict(os.environ, NICONICO_UI_FONT=str(font), NICO_WATCH_UI_TRACE=str(trace),
               NICONICO_FIXTURE_LIBRARY_DIR=str(work), NICO_CATALOG_TEST_ACCOUNT='1')
    if screen is not None:
        env.update(DISPLAY=screen, LIBGL_ALWAYS_SOFTWARE='1', LP_NUM_THREADS='2',
                   XDG_CACHE_HOME=str(work / 'cache'))
    env.pop('NICO_WATCH_SYNTHETIC_SESSION', None)
    with log.open('wb') as output:
        process = subprocess.Popen([app, '--watch-ui-fixture', str(port), '--gui-stream'],
                                   env=env, stdout=output, stderr=subprocess.STDOUT)
    probe = Probe(trace, process)
    try:
        gui = Controls(probe, env, screen, process)
        yield probe, gui
        gui.close()
        assert process.wait(timeout=8) == 0
    except (AssertionError, OSError, subprocess.SubprocessError):
        for file in (log, trace):
            if file.exists():
                print(file.read_text(encoding='utf-8', errors='replace')[-4800:], flush=True)
        raise
    finally:
        if process.poll() is None:
            process.kill()
            process.wait(timeout=6)


def settings_then_save(probe, gui, backend, query):
    def state(panel, account, count):
        probe.until(lambda: [panel, account, 'false', str(count), backend]
                    in probe.rows('catalog-shell') or None)

    state('search', 'signed_out', 0)
    settings = next(row for row in probe.rows('catalog-shell-control') if row[0] == 'catalog-settings')
    gui.button('saved')
    state('saved', 'signed_out', 0)
    probe.until(lambda: any(row[0] == 'catalog-saved-panel'
                            for row in probe.rows('catalog-shell-control')) or None)
    gui.key('Escape')
    state('search', 'signed_out', 0)
    probe.until(lambda: next(row for row in reversed(probe.rows('catalog-shell-control'))
                             if row[0] == 'catalog-settings') == settings or None)
    gui.button('settings')
    state('settings', 'signed_out', 0)
    gui.button('signin')
    probe.until(lambda: ['sign_in', 'signed_out'] in probe.rows('catalog-account-result') or None)
    assert probe.rows('catalog-account-result')[:3] == [
        ['startup', 'signed_out'], ['preflight_sign_in', 'signed_out'], ['sign_in', 'signed_out']]
    gui.button('account')
    probe.until(lambda: ['settings', 'signed_out'] in probe.rows('catalog-account-result') or None)
    gui.button('recheck')
    state('settings', 'unavailable', 0)
    assert ['recheck', 'unavailable'] in probe.rows('catalog-account-result')
    gui.key('Escape')
    state('search', 'unavailable', 0)
    qx, qy, sx, sy, lx, ly, tx, ty, sox, soy, dx, dy, *_ = probe.rows('catalog-controls')[0]
    gui.edit_query(query)
    gui.click(sox, soy)
    gui.click(dx, dy)
    gui.click(tx, ty)
    probe.until(lambda: ['ready', '0', '1'] in probe.rows('catalog-response') or None)
    gui.button('save')
    state('search', 'unavailable', 1)
    gui.click(sox, soy)
    probe.until(lambda: probe.rows('catalog-response').count(['ready', '0', '1']) == 2 or None)
    gui.button('save')
    state('search', 'unavailable', 2)
    gui.button('saved')
    state('saved', 'unavailable', 2)


def exercise(app, font, work, screen, port, requests, pairs):
    backend, query = ('media_foundation', '合成タグ') if screen is None else ('unavailable', 'synthetic')
    with session(app, font, port, work, screen, 'first') as (probe, gui):
        settings_then_save(probe, gui, backend, query)

    document = json.loads((work / 'niconico-desktop-v-fixture' / 'library.json').read_text(encoding='utf-8'))
    saved = document['searches']
    assert len(saved) == 2 and all(row['key']['text'] == query for row in saved), document
    assert not document['bookmarks'] and not document['history'], document

    with session(app, font, port, work, screen, 'restarted') as (probe, gui):
        probe.until(lambda: ['search', 'signed_out', 'false', '2', backend]
                    in probe.rows('catalog-shell') or None)
        gui.button('saved')
        probe.until(lambda: ['saved', 'signed_out', 'false', '2', backend]
                    in probe.rows('catalog-shell') or None)
        probe.until(lambda: any(r[0] == 'catalog-saved-panel'
                                for r in probe.rows('catalog-shell-control')) or None)
        gui.key('Down')
        gui.key('Return')
        probe.until(lambda: ['ready', '0', '1'] in probe.rows('catalog-response') or None)
        assert len(probe.rows('catalog-account-result')) == 1
        assert [r for r in requests if r.startswith('catalog:')] == [
            'catalog:+viewCounter:0:tagsExact', 'catalog:+lastCommentTime:0:tagsExact',
            'catalog:+viewCounter:0:tagsExact'], requests
        assert not pairs and set(requests) <= {
            'search', 'thumbnail', 'catalog:+viewCounter:0:tagsExact',
            'catalog:+lastCommentTime:0:tagsExact'}
    print(f'Opt-in settings: {backend}, cancelled sign-in fixture, offline recheck; '
          f'saved tag {query!r} reopened by keyboard with its original sort after restart', flush=True)


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('font', type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='nico-gui-shell-') as temp:
        folder = Path(temp)
        screen_context = nullcontext(None) if os.name == 'nt' else display(folder)
        with screen_context as screen, upstream({}, catalog=True) as (port, requests, pairs):
            exercise(args.app.resolve(), args.font.resolve(), folder, screen, port, requests, pairs)
