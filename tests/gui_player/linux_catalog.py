"""Drive the opt-in catalog with isolated Snapshot and thumbnail fixtures."""

from argparse import ArgumentParser
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from PIL import Image

test_dir = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(test_dir), str(test_dir / 'standard_vod')]
from windows_mf_gui import Probe
from windows_watch_gui import ART_RGB, VIDEO_ID, upstream
from xvfb_harness import close_window, display


def test_desktop(app, font, work):
    trace = work / 'catalog.trace'
    log = work / 'catalog.log'
    with display(work) as screen, upstream({}, catalog=True) as (port, requests, pairs):
        env = {key: os.environ[key] for key in ('PATH', 'LD_LIBRARY_PATH') if key in os.environ}
        env.update(DISPLAY=screen, LIBGL_ALWAYS_SOFTWARE='1', LP_NUM_THREADS='2',
                   NICONICO_UI_FONT=str(font), NICO_WATCH_UI_TRACE=str(trace),
                   XDG_CONFIG_HOME=str(work / 'config'), XDG_DATA_HOME=str(work / 'data'),
                   XDG_CACHE_HOME=str(work / 'cache'))
        with log.open('wb') as output:
            process = subprocess.Popen([app, '--watch-ui-fixture', str(port), '--gui-stream'],
                                       env=env, stdout=output, stderr=subprocess.STDOUT)
        probe = Probe(trace, process)
        typed = ''
        try:
            def operation(*args):
                return subprocess.check_output(['xdotool', *args], env=env, text=True, timeout=6)

            wid = operation('search', '--sync', '--onlyvisible', '--name', '^Niconico Desktop V$').splitlines()[0]
            operation('windowfocus', wid)
            controls = probe.until(lambda: next(iter(probe.rows('catalog-controls')), None))
            query, keyword, results, tag, sort, direction, previous, next_page = zip(
                controls[::2], controls[1::2])

            def click(at):
                operation('mousemove', '--window', wid, *at, 'click', '1')

            def type_query(term):
                nonlocal typed
                click(query)
                operation('key', 'End', *(['BackSpace'] * len(typed)))
                operation('type', '--clearmodifiers', term)
                typed = term

            def expect(action, state, offset, count):
                before = len(probe.rows('catalog-response'))
                action()
                expected = [state, str(offset), str(count)]
                probe.until(lambda: expected in probe.rows('catalog-response')[before:] or None)

            type_query('synthetic')
            expect(lambda: click(keyword), 'ready', 0, 32)
            assert ['loading', '0'] in probe.rows('catalog-request')
            card = probe.until(lambda: next((row for row in probe.rows('catalog-card')
                                             if row[0] == VIDEO_ID), None))
            thumb_x, thumb_y = map(int, card[1:3])
            shot = work / 'catalog.png'

            def drawn_artwork():
                subprocess.run(['import', '-window', wid, '-crop', f'1x1+{thumb_x}+{thumb_y}', shot],
                               env=env, check=True, timeout=5)
                with Image.open(shot) as image:
                    return image.convert('RGB').getpixel((0, 0)) == ART_RGB or None

            probe.until(drawn_artwork)
            operation('windowsize', '--sync', wid, '700', '710')
            probe.until(lambda: any(row[:2] == ['card-' + VIDEO_ID, '700']
                                    and '1|投稿日時 2025-01-02 03:04 +09:00|ユーザーID 987650002|再生数 5000000000 コメント数 0'
                                    in ' '.join(row[2:]) for row in probe.rows('catalog-metadata')) or None)
            probe.until(lambda: any(row[:2] == ['card-sm987650002', '700']
                                    and ' '.join(row[2:]).endswith('+09:00||')
                                    for row in probe.rows('catalog-metadata')) or None)
            narrow_card = next(row for row in reversed(probe.rows('catalog-card')) if row[0] == VIDEO_ID)
            click((narrow_card[3], str(int(narrow_card[4]) + 24)))
            operation('key', 'Tab', 'Tab', 'Return')
            probe.until(lambda: any(row[:2] == ['detail', '700']
                                    and ' '.join(row[2:]).endswith('再生数 5000000000 コメント数 0')
                                    for row in probe.rows('catalog-metadata')) or None)
            operation('key', 'Alt+Left')
            probe.until(lambda: probe.rows('catalog-view')[-1][:2] == ['results', VIDEO_ID] or None)
            operation('windowsize', '--sync', wid, '1020', '710')
            probe.until(lambda: probe.rows('catalog-card')[-1] and next(
                (row for row in reversed(probe.rows('catalog-card')) if row[0] == VIDEO_ID), None) == card or None)
            # Focus the card's metadata, leaving title and thumbnail actions distinct.
            click((card[3], str(int(card[4]) + 24)))
            operation('key', 'Down')
            probe.until(lambda: ['sm987650002'] in probe.rows('catalog-selection') or None)
            operation('key', 'Home')
            probe.until(lambda: probe.rows('catalog-selection')[-1] == [VIDEO_ID] or None)
            expect(lambda: click(sort), 'ready', 0, 32)
            expect(lambda: click(direction), 'ready', 0, 32)
            expect(lambda: click(next_page), 'ready', 32, 1)
            probe.until(lambda: any(row[0] == 'sm987650033' for row in probe.rows('catalog-card')) or None)
            expect(lambda: click(previous), 'ready', 0, 32)
            # Title opens details; Back preserves the clicked card and a scrolled page.
            first_count = requests.count('search')
            click((card[3], str(int(card[4]) + 24)))
            operation('key', 'End')
            def scrolled_last():
                row = probe.rows('catalog-view')[-1]
                return row if row[:2] == ['results', 'sm987650032'] and float(row[2]) > .6 else None
            before = probe.until(scrolled_last)
            operation('key', 'Return')
            probe.until(lambda: any(row[0] == 'sm987650032' for row in probe.rows('catalog-detail')) or None)
            assert not probe.rows('catalog-play')
            back = probe.until(lambda: next((row for row in reversed(probe.rows('catalog-shell-control'))
                                             if row[0] == 'catalog-back'), None))
            click(back[1:])
            probe.until(lambda: probe.rows('catalog-view')[-1] == before or None)
            assert requests.count('search') == first_count + 1
            operation('key', 'Home')
            probe.until(lambda: probe.rows('catalog-view')[-1][:2] == ['results', VIDEO_ID]
                        and float(probe.rows('catalog-view')[-1][2]) < .01 or None)
            operation('key', 'Tab', 'Tab', 'Return')
            probe.until(lambda: probe.rows('catalog-detail')[-1][0] == VIDEO_ID or None)
            operation('key', 'Alt+Left')
            probe.until(lambda: probe.rows('catalog-view')[-1][:2] == ['results', VIDEO_ID] or None)
            expect(lambda: click(tag), 'ready', 0, 1)
            type_query('empty')
            expect(lambda: operation('key', 'Return'), 'empty', 0, 0)
            type_query('limited')
            expect(lambda: click(keyword), 'rate_limited', 0, 0)
            type_query(VIDEO_ID)
            expect(lambda: click(keyword), 'ready', 0, 1)
            type_query(f'https://www.nicovideo.jp/watch/{VIDEO_ID}')
            expect(lambda: operation('key', 'Return'), 'ready', 0, 1)
            assert [r for r in requests if r.startswith('catalog:') and not r.endswith(':')][:6] == [
                'catalog:-startTime:0:title,description,tags',
                'catalog:-viewCounter:0:title,description,tags',
                'catalog:+viewCounter:0:title,description,tags',
                'catalog:+viewCounter:32:title,description,tags',
                'catalog:+viewCounter:0:title,description,tags',
                'catalog:+viewCounter:0:tagsExact',
            ], requests
            assert requests.count('search') == 13 and 'thumbnail' in requests and not pairs, requests
            close_window(screen, wid)
            assert process.wait(timeout=8) == 0
        except (AssertionError, OSError, subprocess.SubprocessError):
            for file in (log, trace):
                if file.exists():
                    print(file.read_text(encoding='utf-8', errors='replace')[-4500:], flush=True)
            print(f'Fixture requests {requests}', flush=True)
            raise
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=5)


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('font', type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='nico-gui-catalog-') as folder:
        test_desktop(args.app.resolve(), args.font.resolve(), Path(folder))
    print('Opt-in catalog: keyword/tag/ID, sorting, paging, loading/empty/rate limit, metadata and visible artwork')
