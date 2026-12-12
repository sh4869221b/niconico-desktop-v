"""Synthetic sentinels for the hosted Windows guest-only launcher tests."""

import ctypes
from hashlib import sha256
import json
from pathlib import Path
import re


def profiles():
    # Like the launcher, resolve the OS folder before overriding the test environment.
    local = ctypes.create_unicode_buffer(260)
    assert ctypes.windll.shell32.SHGetFolderPathW(None, 0x1c, None, 0, local) == 0
    return {item for item in Path(local.value).glob('NicoV-Visitor-*')
            if re.fullmatch('NicoV-Visitor-[0-9a-f]{32}', item.name)}


def snapshot(folder):
    return {item.relative_to(folder): (item.stat().st_mtime_ns, item.read_bytes() if item.is_file() else None)
            for item in folder.rglob('*')}


def decoys(work, env, video_id='sm987650001'):
    folder = work / 'ordinary'
    folder.mkdir()
    document = {'version': 1, 'searches': [],
                'bookmarks': [{'target': {'kind': 'mylist', 'id': '987650001'}, 'name': 'Synthetic'}],
                'history': [{'video_id': video_id, 'watched_at_ms': 1735732800000, 'name': 'Synthetic'}]}
    rule = sha256(f'{video_id}/nvc:fixture-user-00000000000000'.encode()).hexdigest()
    for name in ('NiconicoDesktopV', 'NiconicoDesktopV-Portable', 'niconico-desktop-v-fixture'):
        directory = folder / name
        directory.mkdir()
        (directory / 'library.json').write_text(json.dumps(document), encoding='utf-8')
        (directory / 'comment-ng-v1.txt').write_bytes(f'NiconicoDesktopV NG 1\n{video_id}/{rule}\n'.encode())
    for name in ('NiconicoDesktopV-WebView2', 'NiconicoDesktopV-WebView2-Portable'):
        (folder / name).mkdir()
        (folder / name / 'synthetic-marker').write_bytes(b'untouched')
    (folder / 'v_gui_feathericon.ttf').write_bytes(b'not a font')
    # All ordinary/app/probe targets are synthetic. No real profile is opened.
    env.update(LOCALAPPDATA=str(folder), APPDATA=str(folder), XDG_CACHE_HOME=str(folder),
               NICONICO_UI_FONT=str(folder / 'absent.otf'), NICONICO_FIXTURE_LIBRARY_DIR=str(folder),
               NICO_CATALOG_TEST_ACCOUNT='1', NICO_WATCH_SYNTHETIC_SESSION='1',
               WEBVIEW2_USER_DATA_FOLDER=str(folder / 'NiconicoDesktopV-WebView2'),
               FONTCONFIG_FILE=str(folder / 'absent.conf'), FONTCONFIG_PATH=str(folder))
    return folder, snapshot(folder), profiles()


def verify_decoys(state):
    folder, before, previous = state
    assert snapshot(folder) == before, 'an ordinary profile decoy changed'
    added = profiles() - previous
    assert len(added) == 1, 'expected exactly one fresh visitor directory'
    root, = added
    assert (root / 'v_gui_feathericon.ttf').stat().st_size > 1024
    assert not any(path.name.startswith(('NiconicoDesktopV', 'niconico-desktop-v-fixture'))
                   or path.name in ('library.json', 'comment-ng-v1.txt', '.library.lock')
                   for path in root.rglob('*'))
    print('Fresh visitor font directory, ordinary/portable/fixture decoys unchanged, no library or NG files',
          flush=True)
    return root
