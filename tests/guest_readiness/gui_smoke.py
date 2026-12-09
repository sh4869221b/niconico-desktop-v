"""Drive the normal Linux guest UI against synthetic Snapshot HTTPS responses."""
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import socketserver
import ssl
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'incremental'))
from smoke import close_window, display

HOST = 'snapshot.search.nicovideo.jp'
SNAPSHOT = '/api/v2/snapshot/video/contents/search'
SEARCH_TERM = 'SyntheticCatalogProbe'
VIDEO_ID = 'sm987650063'
FIELDS = {
    'contentId', 'title', 'description', 'thumbnailUrl', 'startTime', 'lastCommentTime',
    'tags', 'lengthSeconds', 'viewCounter', 'commentCounter', 'likeCounter',
    'mylistCounter', 'userId', 'channelId',
}


def header_lines(reader):
    lines = []
    for _ in range(32):
        line = reader.readline(4096)
        if line == b'\r\n':
            return lines
        if not line.endswith(b'\r\n'):
            break
        lines.append(line[:-2])
    raise ValueError('invalid synthetic HTTP header')


class SnapshotHandler(socketserver.StreamRequestHandler):
    def handle(self):
        self.request.settimeout(5)
        try:
            connect, *_ = header_lines(self.rfile)
            if connect.split()[:2] != [b'CONNECT', f'{HOST}:443'.encode()]:
                raise ValueError('unexpected CONNECT target')
            self.request.sendall(b'HTTP/1.1 200 Connection Established\r\n\r\n')
            with self.server.tls.wrap_socket(self.request, server_side=True) as socket:
                with socket.makefile('rb') as stream:
                    request, *headers = header_lines(stream)
                method, target, _ = request.decode('ascii').split()
                path = urlsplit(target)
                query = parse_qs(path.query, keep_blank_values=True)
                if method != 'GET' or path.path != SNAPSHOT or path.netloc:
                    raise ValueError('unexpected public request')
                if set(query.get('fields', [''])[0].split(',')) != FIELDS or any(
                        header.lower().startswith((b'cookie:', b'authorization:')) for header in headers):
                    raise ValueError('unexpected fields or credential headers')
                if query.get('q') == [SEARCH_TERM]:
                    kind, title = 'keyword', 'GuestAlpha'
                elif query.get('q') == [''] and query.get('filters[contentId][0]') == [VIDEO_ID]:
                    kind, title = 'exact-id', 'GuestDetail'
                else:
                    raise ValueError('unexpected synthetic query')
                self.server.events.append(kind)
                row = {
                    'contentId': VIDEO_ID,
                    'title': title,
                    'description': 'Synthetic metadata only',
                    'tags': 'synthetic',
                    'lengthSeconds': 12,
                    # Unknown fields are untrusted. The normal client must
                    # not treat them as a delivery contract or request them.
                    'playback': {'container': 'MP4', 'codec': 'avc1',
                                 'manifestUrl': 'https://media.example.invalid/synthetic.m3u8'},
                }
                body = json.dumps({'meta': {'status': 200, 'totalCount': 1}, 'data': [row]}).encode()
                socket.sendall(f'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n'
                               f'Content-Length: {len(body)}\r\nConnection: close\r\n\r\n'.encode() + body)
                try:
                    socket.unwrap().close()
                except (OSError, ssl.SSLError):
                    # The client may close the tunnel after consuming the reply.
                    pass
        except (OSError, ValueError):
            self.server.events.append('unexpected-request')


@contextmanager
def snapshot_proxy(folder):
    key, ca = folder / 'synthetic.key', folder / 'synthetic.crt'
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
                    '-subj', f'/CN={HOST}', '-addext', f'subjectAltName=DNS:{HOST}',
                    '-keyout', key, '-out', ca], check=True, capture_output=True)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(ca, key)
    with socketserver.ThreadingTCPServer(('127.0.0.1', 0), SnapshotHandler) as server:
        server.tls = tls
        server.events = []
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield f'http://127.0.0.1:{server.server_address[1]}', ca, server.events
        finally:
            server.shutdown()
            thread.join(timeout=3)


def test_desktop(app, font, folder):
    with display(folder) as screen, snapshot_proxy(folder) as (proxy, ca, events):
        env = {key: os.environ[key] for key in ('PATH', 'LD_LIBRARY_PATH') if key in os.environ}
        env.update(DISPLAY=screen, LIBGL_ALWAYS_SOFTWARE='1', LP_NUM_THREADS='2', OMP_THREAD_LIMIT='1',
                   NICONICO_UI_FONT=str(font), https_proxy=proxy, SSL_CERT_FILE=str(ca),
                   XDG_CONFIG_HOME=str(folder / 'config'), XDG_CACHE_HOME=str(folder / 'cache'),
                   XDG_DATA_HOME=str(folder / 'data'))
        process = subprocess.Popen([app], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        ui_window = None
        try:
            def operation(*args):
                return subprocess.check_output(['xdotool', *args], env=env, text=True, timeout=4)
            ui_window = subprocess.check_output(
                ['xdotool', 'search', '--sync', '--onlyvisible', '--name', '^Niconico Desktop V$'],
                env=env, text=True, timeout=10).splitlines()[0]

            def submit(text):
                operation('windowfocus', ui_window, 'mousemove', '--window', ui_window, '200', '105',
                          'click', '1', 'key', 'Control_L+a')
                operation('type', '--clearmodifiers', text)
                operation('key', 'Return')

            def wait_for_title(expected):
                image = folder / f'{expected}.png'
                title_crop = folder / 'title-crop.png'
                finish = time.monotonic() + 16
                while time.monotonic() < finish:
                    subprocess.run(['import', '-window', ui_window, '-crop', '360x42+430+365',
                                    '+repage', '-resize', '200%', title_crop],
                                   env=env, check=True, timeout=5)
                    ocr = subprocess.run(['tesseract', title_crop, 'stdout', '-l', 'eng', '--psm', '7'],
                                         env=env, capture_output=True, check=True, text=True, timeout=8)
                    if expected.lower() in ''.join(ocr.stdout.lower().split()):
                        subprocess.run(['import', '-window', ui_window, image], env=env, check=True, timeout=5)
                        return
                    time.sleep(.2)
                raise AssertionError(f'guest UI did not render {expected}; proxy states {events}')

            submit(SEARCH_TERM)
            wait_for_title('GuestAlpha')
            assert events == ['keyword']
            submit(VIDEO_ID)
            wait_for_title('GuestDetail')
            assert events == ['keyword', 'exact-id']

            # Select the detail row, then exercise the disabled playback action.
            operation('mousemove', '--window', ui_window, '150', '337', 'click', '1')
            operation('mousemove', '--window', ui_window, '645', '642', 'click', '1')
            time.sleep(.35)
            players = subprocess.run(['xdotool', 'search', '--onlyvisible', '--name', '^プレイヤー'],
                                     env=env, capture_output=True, timeout=4)
            assert not players.stdout.strip(), 'guest metadata opened a player'
            assert process.poll() is None, 'guest application closed during playback check'
            children = subprocess.run(['ps', '--ppid', str(process.pid), '-o', 'pid='],
                                      env=env, capture_output=True, text=True, timeout=4)
            assert children.returncode in (0, 1) and not children.stdout.strip(), 'unexpected player child'
            assert events == ['keyword', 'exact-id'], 'guest metadata requested a delivery resource'
            subprocess.run(['import', '-window', ui_window, folder / 'guest-selected.png'],
                           env=env, check=True, timeout=5)
            close_window(screen, ui_window)
            assert process.wait(timeout=8) == 0
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=5)
    print('guest UI: keyword and exact-ID metadata rendered; no delivery request or player child')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('font', type=Path)
    parser.add_argument('--output', type=Path, help='keep synthetic screenshots and temporary test output')
    args = parser.parse_args()
    if args.output:
        # Keep only synthetic screenshots for review. The ephemeral test
        # certificate and private key are created and removed in the temp tree.
        args.output.mkdir()
    with tempfile.TemporaryDirectory(prefix='nico-guest-ui-') as temp:
        folder = Path(temp)
        try:
            test_desktop(args.app.resolve(), args.font.resolve(), folder)
        finally:
            if args.output:
                for shot in folder.glob('*.png'):
                    (args.output / shot.name).write_bytes(shot.read_bytes())


if __name__ == '__main__':
    main()
