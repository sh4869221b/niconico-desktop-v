"""Check bookmarks, allowlisted description links, and existing visit data in the opt-in GUI."""

from argparse import ArgumentParser
from contextlib import nullcontext
import json
import os
from pathlib import Path
import tempfile

from catalog_shell import session
from windows_watch_gui import VIDEO_ID, upstream
from xvfb_harness import display


def control(probe, name):
    return probe.until(lambda: any(row[0] == 'catalog-' + name
                                   for row in probe.rows('catalog-shell-control')) or None)


def catalog_video(probe, video_id):
    return probe.until(lambda: next((r for r in reversed(probe.rows('catalog-library-video'))
                                    if r[0] == video_id), None))


def exercise(app, font, work, screen, port, requests, pairs):
    folder = work / 'niconico-desktop-v-fixture'
    folder.mkdir()
    path = folder / 'library.json'
    saved_bookmark = {'target': {'kind': 'mylist', 'id': '987650001'}, 'name': 'Legacy bookmark'}
    history = [{'video_id': VIDEO_ID, 'watched_at_ms': 1735732800000, 'name': 'Synthetic visit'}]
    path.write_text(json.dumps({'version': 1, 'searches': [], 'bookmarks': [saved_bookmark],
                                'history': history}), encoding='utf-8')
    with session(app, font, port, work, screen, 'library-first') as (probe, gui):
        gui.button('bookmarks')
        control(probe, 'bookmarks-panel')
        gui.key('Return')
        probe.until(lambda: ['1', 'この登録先の公開一覧には未対応です']
                    in probe.rows('catalog-library-state') or None)
        assert requests == []
        gui.button('bookmark-url')
        gui.type_text('https://www.nicovideo.jp/user/987650002/video')
        gui.button('bookmark-save')
        probe.until(lambda: ['2', '登録しました'] in probe.rows('catalog-library-state') or None)

    saved = json.loads(path.read_text(encoding='utf-8'))
    assert saved['history'] == history and not saved['searches'], saved
    assert saved['bookmarks'][1] == saved_bookmark, saved
    assert saved['bookmarks'][0]['target'] == {'kind': 'publisher', 'id': '987650002'}, saved

    with session(app, font, port, work, screen, 'library-restart') as (probe, gui):
        probe.until(lambda: any(row[0] == '2' for row in probe.rows('catalog-library-state')) or None)
        gui.edit_query('synthetic')
        controls = probe.rows('catalog-controls')[0]
        gui.click(*controls[2:4])
        card = probe.until(lambda: next((r for r in probe.rows('catalog-card') if r[0] == VIDEO_ID), None))
        gui.click(*card[3:5])
        probe.until(lambda: any(r[0] == VIDEO_ID for r in probe.rows('catalog-detail')) or None)
        assert catalog_video(probe, VIDEO_ID)[1] == '前回視聴'
        gui.button('links')
        control(probe, 'links-panel')
        gui.key('Return')
        assert catalog_video(probe, 'sm987650033')[1:] == ['視聴履歴なし']
        probe.until(lambda: any(r[0] == 'sm987650033' for r in probe.rows('catalog-detail')) or None)
        gui.button('back')
        probe.until(lambda: probe.rows('catalog-library-video')[-1][0] == VIDEO_ID or None)
        assert requests.count('search') == 3 and not pairs, requests
        gui.click(*controls[-2:])
        probe.until(lambda: ['ready', '32', '1'] in probe.rows('catalog-response') or None)
        assert requests.count('search') == 4 and not pairs, requests
    with session(app, font, port, work, screen, 'publisher-navigation') as (probe, gui):
        def state(video, enabled, focus=None, scrolled=False):
            def matches():
                rows = probe.rows('catalog-publisher-state')
                if rows and rows[-1][:2] == [video, str(enabled)]:
                    if (focus is None or rows[-1][2] == str(focus)) and (not scrolled or float(rows[-1][3]) > .05):
                        return rows[-1]
            return probe.until(matches)

        gui.edit_query('synthetic')
        controls = probe.rows('catalog-controls')[0]
        gui.click(*controls[2:4])
        card = probe.until(lambda: next((r for r in probe.rows('catalog-card') if r[0] == VIDEO_ID), None))
        gui.click(*card[3:5])
        source = state(VIDEO_ID, 1)
        if screen is not None:
            gui.xdo('windowsize', '--sync', gui.window, '1020', '535')
            gui.xdo('mousemove', '--window', gui.window, '385', '393', 'click', '--repeat', '7', '5')
            probe.until(lambda: any(row[0] == 'catalog-publisher' and int(row[2]) < 518
                                    for row in probe.rows('catalog-shell-control')) or None)
            source = state(VIDEO_ID, 1, scrolled=True)
        search_count = requests.count('search')
        assert not any(item.startswith('publisher:') for item in requests), requests
        gui.button('publisher')
        probe.until(lambda: any(r[0] == 'sm987650032' for r in probe.rows('catalog-card')) or None)
        gui.click(*controls[-2:])
        probe.until(lambda: any(r[0] == 'sm987650033' for r in probe.rows('catalog-card')) or None)
        assert [r for r in requests if r.startswith('publisher:')] == [
            'publisher:987650002:1', 'publisher:987650002:2']
        gui.button('back')
        restored = state(VIDEO_ID, 1, 128)
        if screen is not None:
            restored = state(VIDEO_ID, 1, 128, scrolled=True)
        assert abs(float(restored[3]) - float(source[3])) < .02 and requests.count('search') == search_count
        gui.key('Return')
        probe.until(lambda: requests.count('publisher:987650002:1') == 2 or None)
        gui.button('back')
        state(VIDEO_ID, 1, 128)
        gui.button('back')
        probe.until(lambda: probe.rows('catalog-view')[-1][:2] == ['results', VIDEO_ID] or None)

    for video, enabled in [('sm987650002', 0), ('sm987650004', 0), ('sm987650003', 1)]:
        with session(app, font, port, work, screen, video) as (probe, gui):
            gui.edit_query(video)
            gui.key('Return')
            state(video, enabled)
            if enabled:
                gui.button('publisher')
                probe.until(lambda: ['unavailable', '0', '0'] in probe.rows('catalog-response') or None)
                gui.button('back')
                state(video, 1, 128)
    assert [r for r in requests if r.startswith('publisher:')][-2:] == [
        'publisher:987650002:1', 'publisher:987650005:1']
    print('Publisher detail links: pages, keyboard and Back, missing/channel fallback and unavailable user',
          flush=True)

    assert json.loads(path.read_text(encoding='utf-8')) == saved
    print('Opt-in library: old bookmark and visit shown, bookmark persisted, validated video link opened, '
          'original search and pagination restored', flush=True)


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('font', type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='nico-gui-library-') as temp:
        folder = Path(temp)
        screen_context = nullcontext(None) if os.name == 'nt' else display(folder)
        with screen_context as screen, upstream({}, catalog=True) as (port, requests, pairs):
            exercise(args.app.resolve(), args.font.resolve(), folder, screen, port, requests, pairs)
