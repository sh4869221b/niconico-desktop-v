"""Exercise the ordinary Windows search and player against synthetic HLS upstreams."""

from argparse import ArgumentParser
from contextlib import contextmanager
import ctypes as c
from ctypes import wintypes as w
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import struct
from threading import Thread
from urllib.parse import parse_qs, urlsplit
import zlib

from windows_mf_gui import Probe, region_colors
from windows_presentation import Desktop


VIDEO_ID = 'sm987650001'
SECOND_VIDEO = 'sm987650002'
TITLE = 'Synthetic search and watch'
CUE_TIMES = [start + i * 12 for start in (100, 2530, 3750, 5270, 6490) for i in range(12)]
ART_HOST = 'nicovideo.cdn.nimg.jp'
ART_PATH = '/thumbnails/synthetic.png'
ART_RGB = (36, 146, 211)


def catalog_thumbnail():
    def chunk(kind, payload):
        return struct.pack('>I', len(payload)) + kind + payload + struct.pack(
            '>I', zlib.crc32(kind + payload))

    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 16, 9, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress((b'\0' + bytes(ART_RGB) * 16) * 9))
            + chunk(b'IEND', b''))


def catalog_snapshot(query):
    term = query.get('q', [''])[0]
    targets = query.get('targets', [''])[0]
    exact = query.get('filters[contentId][0]', [''])[0]
    offset = int(query.get('_offset', ['0'])[0])
    if term == 'limited':
        return 429, 0, []
    if (term, targets) in (('empty', 'title,description,tags'), ('"empty"', 'tagsExact')):
        return 200, 0, []
    if term == 'synthetic' and targets == 'title,description,tags':
        total = 33
    elif (term in ('"synthetic"', '"合成タグ"') and targets == 'tagsExact'
          or term == '' and exact in {f'sm{987650001 + row}' for row in range(33)}):
        total = 1
    else:
        return 400, 0, []
    limit = int(query.get('_limit', ['1'])[0])
    data = []
    for row in range(offset, min(total, offset + limit)):
        video_id = exact if exact else f'sm{987650001 + row}'
        description = ('Synthetic metadata and media sm987650033 mylist/987650001 '
                       'https://example.invalid/watch/sm987650099') if video_id == VIDEO_ID else ''
        metadata = ({'userId': 987650002, 'viewCounter': 5000000000, 'commentCounter': 0}
                    if video_id == VIDEO_ID else {'userId': None, 'commentCounter': None})
        if video_id == 'sm987650004':
            metadata['channelId'] = 987650004
        if video_id == 'sm987650003':
            metadata['userId'] = 987650005
        data.append({**metadata, 'contentId': video_id, 'title': TITLE if video_id == VIDEO_ID else f'Example {video_id}',
                     'description': description, 'tags': 'synthetic media',
                     'startTime': '2025-01-02T03:04:05+09:00', 'lengthSeconds': 8,
                     'thumbnailUrl': f'https://{ART_HOST}{ART_PATH}'})
    return 200, total, data


def media(ffmpeg, root):
    video = ['testsrc2=size=640x360:rate=25:duration=8']
    audio = ['sine=frequency=440:sample_rate=48000:duration=8']
    for name, feed, codec in (
            ('video', video, ['-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-g', '50', '-sc_threshold', '0']),
            ('audio', audio, ['-c:a', 'aac', '-ac', '2'])):
        subprocess.run([ffmpeg, '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', *feed,
                        *codec, '-f', 'hls', '-hls_playlist_type', 'vod', '-hls_time', '2',
                        '-hls_segment_type', 'fmp4', '-hls_fmp4_init_filename', name + '.mp4',
                        '-hls_segment_filename', name + '%02d.m4s', name + '.m3u8'],
                       cwd=root, check=True)
    (root / 'master.m3u8').write_text(
        '#EXTM3U\n#EXT-X-VERSION:7\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Synthetic",DEFAULT=YES,'
        'AUTOSELECT=YES,URI="audio.m3u8"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1000000,RESOLUTION=640x360,'
        'CODECS="avc1.64001e,mp4a.40.2",AUDIO="audio"\nvideo.m3u8\n', encoding='ascii')
    return {p.name: p.read_bytes() for p in root.iterdir() if p.is_file()}


@contextmanager
def upstream(files, denied=False, signed=False, catalog=False, long_comments=False, two_videos=False,
             watch_gate=None, account_code=None, watch_error=None):
    requests = []
    pairs = []

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def send(self, code, data, content_type, cookie=False):
            self.send_response(code)
            self.send_header('Content-Type', content_type)
            self.send_header('Content-Length', len(data))
            if cookie:
                self.send_header('Set-Cookie', 'domand_bid=synthetic-grant; '
                                 'Domain=.domand.nicovideo.jp; Path=/; Max-Age=60; Secure; HttpOnly')
            self.end_headers()
            if self.command != 'HEAD':
                self.wfile.write(data)

        def api(self, data, code=200, cookie=False):
            body = json.dumps({'meta': {'status': code}, 'data': data}).encode()
            self.send(code, body, 'application/json', cookie)

        def do_HEAD(self):
            self.do_GET()

        def do_GET(self):
            path = urlsplit(self.path).path
            watch_variant = 'v3' if signed else 'v3_guest'
            alternate = two_videos and path.endswith('/' + SECOND_VIDEO)
            media_id = SECOND_VIDEO if alternate else VIDEO_ID
            watch_path = f'/fixture/www.nicovideo.jp/api/watch/{watch_variant}/{media_id}'
            if path == '/fixture/nvapi.nicovideo.jp/v1/users/me' and account_code is not None:
                if self.headers.get('Cookie') != 'user_session=synthetic-watch-session':
                    return self.send_error(403)
                requests.append('account')
                return self.api({'id': 123}, account_code)
            if path.startswith('/fixture/www.nicovideo.jp/api/watch/') and path != watch_path:
                requests.append('wrong-watch-route')
            if path != watch_path and self.headers.get('Cookie', '').startswith('user_session='):
                return self.send_error(400)
            if path == '/fixture/snapshot.search.nicovideo.jp/api/v2/snapshot/video/contents/search':
                requests.append('search')
                if catalog:
                    query = parse_qs(urlsplit(self.path).query, keep_blank_values=True)
                    requests.append('catalog:' + ':'.join(query.get(key, [''])[0] for key in
                                                          ('_sort', '_offset', 'targets')))
                    code, total, rows = catalog_snapshot(query)
                    if two_videos:
                        for video in rows:
                            if video['contentId'] == SECOND_VIDEO:
                                video['commentCounter'] = 5_700_000
                    body = {'meta': {'status': code, 'totalCount': total}, 'data': rows}
                    return self.send(code, json.dumps(body).encode(), 'application/json')
                data = {'meta': {'status': 200, 'totalCount': 1},
                        'data': [{'contentId': VIDEO_ID, 'title': TITLE, 'lengthSeconds': 8}]}
                return self.send(200, json.dumps(data).encode(), 'application/json')
            if catalog and path.startswith('/fixture/nvapi.nicovideo.jp/v3/users/'):
                user = path.split('/')[-2]
                query = parse_qs(urlsplit(self.path).query, keep_blank_values=True)
                if self.headers.get('Cookie') or self.headers.get('Authorization') or query['sortKey'] != ['registeredAt']:
                    return self.send_error(403)
                page = query['page'][0]
                requests.append(f'publisher:{user}:{page}')
                if user != '987650002':
                    return self.api({}, 404)
                video_id = 'sm987650032' if page == '1' else 'sm987650033'
                return self.api({'totalCount': 33, 'hasNext': page == '1', 'items': [
                    {'watchId': video_id, 'isPublic': True, 'essential': {
                        'id': video_id, 'title': f'Synthetic uploader video {page}',
                        'owner': {'id': user, 'ownerType': 'user', 'name': '合成投稿者'}}}
                ]})
            if catalog and path == f'/fixture/{ART_HOST}{ART_PATH}':
                if self.headers.get('Cookie') or self.headers.get('Authorization'):
                    return self.send_error(403)
                requests.append('thumbnail')
                return self.send(200, catalog_thumbnail(), 'image/png')
            if path == watch_path:
                expected = 'user_session=synthetic-watch-session' if signed else None
                if self.headers.get('Cookie') != expected:
                    return self.send_error(403)
                requests.append('signed-watch' if signed else 'guest')
                if watch_gate is not None and not watch_gate.wait(timeout=15):
                    return self.api({}, 503)
                if watch_error:
                    return self.api({}, watch_error)
                if denied:
                    return self.api({}, 403)
                targets = [{'id': '123', 'fork': 'main'}, {'id': '456', 'fork': 'owner'}] if alternate else []
                return self.api({
                    'video': {'id': media_id, 'title': TITLE},
                    'client': {'watchTrackId': 'fixture'},
                    'media': {'domand': {
                        'videos': [{'id': 'v-high', 'isAvailable': True, 'qualityLevel': 100},
                                   {'id': 'v-low', 'isAvailable': True, 'qualityLevel': 10},
                                   {'id': 'v-denied', 'isAvailable': False, 'qualityLevel': 999}],
                        'audios': [{'id': 'a', 'isAvailable': True, 'qualityLevel': 10}],
                        'accessRightKey': 'fixture-key',
                    }},
                    'comment': {'nvComment': {'server': 'https://public.nvcomment.nicovideo.jp',
                                               'threadKey': 'other-thread' if alternate else 'fixture-thread',
                                               'params': {'targets': targets}}},
                })
            name = path.removeprefix('/fixture/delivery.domand.nicovideo.jp/')
            if name in files:
                if self.headers.get('Cookie') != 'domand_bid=synthetic-grant':
                    return self.send_error(403)
                requests.append(name)
                mime = 'application/vnd.apple.mpegurl' if name.endswith('.m3u8') else 'video/mp4'
                return self.send(200, files[name], mime)
            self.send_error(404)

        def do_POST(self):
            path = urlsplit(self.path).path
            payload = self.rfile.read(int(self.headers.get('Content-Length', '0')))
            if path == f'/fixture/nvapi.nicovideo.jp/v1/watch/{VIDEO_ID}/access-rights/hls' or (
                    two_videos and path == f'/fixture/nvapi.nicovideo.jp/v1/watch/{SECOND_VIDEO}/access-rights/hls'):
                expected = 'user_session=synthetic-watch-session' if signed else None
                if self.headers.get('X-Access-Right-Key') != 'fixture-key' or self.headers.get('Cookie') != expected:
                    return self.send_error(403)
                pairs.append(json.loads(payload)['outputs'])
                return self.api({'contentUrl': 'https://delivery.domand.nicovideo.jp/master.m3u8'}, 201, True)
            if path == '/fixture/public.nvcomment.nicovideo.jp/v1/threads':
                request = json.loads(payload)
                if self.headers.get('Cookie') or self.headers.get('Authorization'):
                    return self.send_error(403)
                if two_videos and request['threadKey'] == 'other-thread':
                    if request['params'] != {'language': 'ja-jp', 'targets': [
                            {'id': '123', 'fork': 'main'}, {'id': '456', 'fork': 'owner'}]}:
                        return self.send_error(400)
                    requests.append('other-comments')
                    attempt = requests.count('other-comments')
                    if attempt == 1:
                        return self.api({'threads': [{'comments': []}]})
                    if attempt == 2:
                        return self.api({}, 403)
                    return self.api({'threads': [{'comments': [
                        {'vposMs': 0, 'body': '合成A', 'commands': ['ue', 'non printable']},
                        {'vposMs': 100, 'body': 'invalid\rrow'},
                        {'vposMs': 180, 'body': '合成B', 'commands': ['yellow']},
                    ]}]})
                if request['threadKey'] != 'fixture-thread':
                    return self.send_error(403)
                requests.append('comments')
                changed = requests.count('comments') >= 3
                return self.api({'threads': [{'comments': [
                    {'vposMs': at,
                     'body': ('合成コメント' * 27 + str(i)) if signed or long_comments
                     else ('Changed synthetic comment' if changed and i == len(CUE_TIMES) - 1
                           else f'Synthetic comment {i}'), 'userId': f'nvc:fixture-user-{i % 3:014d}',
                     'commands': [('ue', 'naka', 'shita')[i // 12 % 3], 'yellow']}
                    for i, at in enumerate(CUE_TIMES)
                ]}]})
            self.send_error(404)

    with ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            yield server.server_port, requests, pairs
        finally:
            server.shutdown()
            worker.join()


def latest_list(check):
    rows = check.rows('service-list')
    return list(map(int, rows[-1])) if rows else None


def visible_cursor(state):
    if state is None:
        return False
    follow, row, selected, offset, viewport, row_height, _ = state[:7]
    return (follow == 1 and row == selected and row >= 0
            and offset <= row * row_height and (row + 1) * row_height <= offset + viewport)


def overlay_cue(check, after, before, group_start):
    rows = check.rows('service-overlay')
    if not rows:
        return None
    position, cue = map(int, rows[-1])
    if after <= position <= before and group_start <= cue <= group_start + 132:
        return [position, cue]
    return None


def wheel_down(desktop, hwnd, x, y):
    point = w.POINT(x, y)
    assert desktop.user.ClientToScreen(hwnd, c.byref(point))
    desktop.post(hwnd, 0x0200, 0, (y << 16) | x)
    desktop.post(hwnd, 0x020A, ((-120 & 0xffff) << 16),
                 ((point.y & 0xffff) << 16) | (point.x & 0xffff))


def exercise_comment_follow(check, desktop, hwnd, px, py, rx, ry, rw):
    follow_x, follow_y, list_x, list_y = map(
        int, check.until(lambda: next(iter(check.rows('service-comment-controls')), None)))
    after_seek = check.until(lambda: row if (row := latest_list(check)) and row[1] == 35 else None)
    assert visible_cursor(after_seek), f'FOLLOW_ON_SEEK_OUTSIDE_VIEW {after_seek}'
    assert after_seek[3] > 0 and after_seek[7] == 1
    assert check.rows('service-comment-title') == [['コメント']], 'Wrong provider comment heading'

    forward_overlay = check.until(lambda: overlay_cue(check, 3950, 4500, 3750))
    wheel_down(desktop, hwnd, list_x, list_y)
    scrolled = check.until(lambda: row if (row := latest_list(check)) and row[0] == 0
                           and row[3] > after_seek[3] and row[7:] == [0, 1] else None)
    assert scrolled[2] == after_seek[2]
    desktop.click(hwnd, list_x, list_y)
    manual = check.until(lambda: row if (row := latest_list(check)) and row[0] == 0
                         and row[2] >= 0 and row[2] != after_seek[2] else None)
    desktop.click(hwnd, rx + int(rw * .15), ry)
    check.until(lambda: check.clock(lambda at, paused, seeking, ended: 1 < at < 1.6 and paused and not seeking))
    backward_overlay = check.until(lambda: overlay_cue(check, 1000, 1600, 100))
    assert latest_list(check)[2:4] == manual[2:4], (manual, latest_list(check))
    assert manual[3] == scrolled[3]
    desktop.click(hwnd, px, py)
    check.until(lambda: check.clock(lambda at, paused, seeking, ended: 2.7 < at < 3.3 and not paused))
    assert latest_list(check)[2:4] == manual[2:4], (manual, latest_list(check))
    desktop.click(hwnd, px, py)
    check.until(lambda: check.clock(lambda at, paused, seeking, ended: 2.7 < at < 3.5 and paused and not seeking))
    desktop.click(hwnd, follow_x, follow_y)
    resumed = check.until(lambda: row if (row := latest_list(check)) and row[0] == 1
                          and row[1] == 23 and visible_cursor(row) else None)
    assert resumed[3] != manual[3] and resumed[7] == 1
    desktop.click(hwnd, px, py)
    check.until(lambda: check.clock(lambda at, paused, seeking, ended: 3.95 < at < 4.5 and not paused))
    advanced = check.until(lambda: row if (row := latest_list(check)) and row[0] == 1
                            and row[1] == 35 and visible_cursor(row) else None)
    assert advanced[3] > resumed[3]
    desktop.click(hwnd, px, py)
    print(json.dumps(dict(comment_seek=after_seek, manually_scrolled=scrolled, follow_off=manual,
                          follow_reenabled=resumed, followed_during_playback=advanced,
                          forward_overlay=forward_overlay, backward_overlay=backward_overlay)), flush=True)


def exercise(app, font, work, port, requests, pairs, audio_probe=None):
    trace = work / 'trace.txt'
    env = dict(os.environ, NICONICO_UI_FONT=str(font), NICO_WATCH_UI_TRACE=str(trace))
    desktop = Desktop()
    args = [app, '--watch-ui-fixture', str(port)]
    process = subprocess.Popen(args, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    check = Probe(trace, process)
    hwnd = None
    try:
        hwnd = check.until(lambda: desktop.window(process))
        desktop.user.SetForegroundWindow(hwnd)
        search = check.until(lambda: next(iter(check.rows('service-search')), None))
        assert float(search[-1]) == 1, search
        qx, qy, sx, sy, lx, ly, bx, by = map(int, search[:-1])
        desktop.click(hwnd, qx, qy)
        for ch in 'synthetic':
            desktop.post(hwnd, 0x0102, ord(ch), 1)
        desktop.click(hwnd, sx, sy)
        check.until(lambda: True if check.rows('service-results') == [['1']] else None)
        assert 'search' in requests
        desktop.click(hwnd, lx, ly)
        desktop.click(hwnd, bx, by)
        controls = check.until(lambda: next(iter(check.rows('service-controls')), None))
        px, py, qx, qy, rx, ry, rw, ix, iy = map(int, controls)
        first = check.until(lambda: check.clock(lambda at, paused, seeking, ended: at >= .5 and not paused))
        assert check.rows('mf-frame') and 'audio.m3u8' in requests
        check.until(lambda: True if check.rows('service-comments') == [[str(len(CUE_TIMES))]] else None)
        colors = check.until(lambda: n if (n := region_colors(desktop, hwnd, ix, iy)) >= 5 else None, 3)
        if audio_probe and audio_probe.is_file():
            try:
                sound = subprocess.run([audio_probe, str(process.pid)], timeout=5,
                                       capture_output=True, text=True)
                print('Process-scoped WASAPI:', sound.stdout.strip(), flush=True)
                if sound.returncode:
                    print(f'Playback sound unverified (probe exit {sound.returncode})', flush=True)
            except (OSError, subprocess.TimeoutExpired):
                print('Playback sound unverified (process loopback could not complete)', flush=True)
        else:
            print('Playback sound unverified (process loopback tool unavailable)', flush=True)
        desktop.click(hwnd, px, py)
        check.until(lambda: check.clock(lambda at, paused, seeking, ended: paused and not ended))
        desktop.click(hwnd, rx + int(rw * .5), ry)
        seek = check.until(lambda: check.clock(lambda at, paused, seeking, ended: 3 < at < 5 and paused and not seeking))
        exercise_comment_follow(check, desktop, hwnd, px, py, rx, ry, rw)
        seek = check.until(lambda: check.clock(lambda at, paused, seeking, ended: 3 < at < 5 and paused and not seeking))
        follow_x, follow_y, list_x, list_y = map(
            int, check.until(lambda: next(iter(check.rows('service-comment-controls')), None)))
        wheel_down(desktop, hwnd, list_x, list_y)
        scrolled = check.until(lambda: row if (row := latest_list(check)) and row[0] == 0
                               and row[3] > 0 else None)
        desktop.click(hwnd, list_x, list_y)
        manual = check.until(lambda: row if (row := latest_list(check)) and row[0] == 0
                             and row[2] >= 0 and row[2] != scrolled[2] else None)

        def switch_quality(open_count, at_before, was_paused):
            last_clock = len(check.rows('mf-clock'))
            desktop.click(hwnd, qx, qy)
            check.until(lambda: True if len(check.rows('service-open')) == open_count
                        and len(check.rows('service-comments')) == open_count else None)

            def restored_clock():
                if len(check.rows('mf-clock')) <= last_clock:
                    return None
                return check.clock(lambda at, paused, seeking, ended:
                                   bool(paused) == was_paused and not seeking and not ended
                                   and abs(at - at_before) < .35)

            return check.until(restored_clock)

        same_at = switch_quality(2, seek, True)
        try:
            preserved = check.until(lambda: row if (row := latest_list(check)) and row[0] == 0
                                    and row[2:4] == manual[2:4] else None, 2)
        except AssertionError as error:
            raise AssertionError(('QUALITY_RESET_MANUAL_VIEWPORT', manual, latest_list(check))) from error
        assert pairs == [[['v-low', 'a'], ['v-high', 'a']], [['v-low', 'a']]], pairs

        changed_at = switch_quality(3, same_at, True)
        changed = check.until(lambda: row if (row := latest_list(check)) and row[0] == 0
                              and row[2:4] == [-1, 0] else None)
        assert pairs[-1] == [['v-high', 'a']], pairs

        desktop.click(hwnd, follow_x, follow_y)
        check.until(lambda: row if visible_cursor(row := latest_list(check)) else None)
        desktop.click(hwnd, px, py)
        active_at = check.until(lambda: check.clock(lambda at, paused, seeking, ended:
                                at >= changed_at + .2 and not paused and not seeking))
        playing_at = switch_quality(4, active_at, False)
        followed = check.until(lambda: row if visible_cursor(row := latest_list(check)) else None)
        assert playing_at >= active_at - .15, (active_at, playing_at)
        assert pairs[-1] == pairs[0], pairs
        print(json.dumps(dict(quality_off_before=manual, quality_off_same_batch=preserved,
                              quality_off_changed_batch=changed, quality_on_playing=followed,
                              paused_before=seek, paused_after=same_at,
                              playing_before=active_at, playing_after=playing_at)), flush=True)
        final = check.until(lambda: check.clock(lambda at, paused, seeking, ended: ended))
        assert {r for r in requests if r.endswith('.m3u8')} >= {'master.m3u8', 'video.m3u8', 'audio.m3u8'}
        frames = check.rows('mf-frame')
        assert len(frames) >= 20 and all(row[2] == '1' for row in frames)
        print(json.dumps({'entry': 'search-result-player', 'synthetic_hls': True, 'frames': len(frames),
                          'desktop_colors': colors, 'playback_seconds': first, 'seek_seconds': seek,
                          'ended_seconds': final, 'quality_requests': len(pairs), 'comments': len(CUE_TIMES),
                          'audio_track': True}), flush=True)
    except (AssertionError, OSError, TypeError):
        if trace.exists():
            tail = trace.read_text(encoding='utf-8', errors='replace')[-6000:]
            print(tail.encode('ascii', 'backslashreplace').decode('ascii'), flush=True)
        print('Comment list states:', check.rows('service-list')[-15:], flush=True)
        print('Overlay states:', check.rows('service-overlay')[-4:], flush=True)
        print('Fixture request categories:', sorted(set(requests)), flush=True)
        raise
    finally:
        if hwnd and process.poll() is None:
            desktop.post(hwnd, 0x0010)
        try:
            process.wait(timeout=6)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=6)


def main():
    parser = ArgumentParser(description=__doc__)
    for key in ('app', 'font', 'ffmpeg', 'work'):
        parser.add_argument(key, type=Path)
    parser.add_argument('--audio-probe', type=Path)
    args = parser.parse_args()
    args.work.mkdir()
    media_root = args.work / 'media'
    media_root.mkdir()
    files = media(args.ffmpeg.resolve(), media_root.resolve())
    with upstream(files) as (port, requests, pairs):
        exercise(args.app, args.font, args.work, port, requests, pairs, audio_probe=args.audio_probe)
    with upstream(files) as (port, requests, pairs):
        result = subprocess.run(
            [args.app, '--watch-ui-fixture', str(port), '--backend=pure-v'],
            env=dict(os.environ, NICONICO_UI_FONT=str(args.font)),
            capture_output=True, text=True, encoding='utf-8', timeout=8,
        )
        assert result.returncode == 1, result
        assert requests == [] and pairs == [], (requests, pairs)
        print('The removed decoder is rejected at startup before any fixture requests', flush=True)


if __name__ == '__main__':
    main()
