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
