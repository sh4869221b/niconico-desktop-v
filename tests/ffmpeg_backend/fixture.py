"""Exercise the isolated FFmpeg decoder boundary through the existing watch relay."""

from argparse import ArgumentParser
from contextlib import contextmanager
from fractions import Fraction
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
from threading import Event, Thread
import time
from urllib.parse import urlsplit


def command(exe, *args, **kwargs):
    return subprocess.run([str(exe), *args], check=True, timeout=25, **kwargs)


def media(ffmpeg, root, *, separate_offset=False):
    for variant, size, flip in (('low', '320x180', ''), ('high', '640x360', ',hflip')):
        command(ffmpeg, '-v', 'error', '-f', 'lavfi', '-i', f'testsrc2=s={size}:r=20:d=4',
                '-vf', "select='not(eq(mod(n,5),1))'" + flip, '-fps_mode', 'vfr',
                '-c:v', 'libx264', '-bf', '0', '-threads', '1', '-g', '32', '-keyint_min', '32',
                '-sc_threshold', '0', '-an', '-f', 'hls', '-hls_playlist_type', 'vod',
                '-hls_time', '2', '-hls_segment_type', 'fmp4', '-hls_fmp4_init_filename',
                f'{variant}.mp4', '-hls_segment_filename', f'{variant}%02d.cmfv',
                f'{variant}.m3u8', cwd=root)
    audio_input = ['-f', 'lavfi', '-i', 'sine=r=48000:d=3.7']
    if separate_offset:
        audio_input = ['-itsoffset', '0.25', *audio_input]
    else:
        audio_input += ['-af', 'adelay=250:all=1']
    command(ffmpeg, '-v', 'error', *audio_input, '-c:a', 'aac', '-ac', '2', '-f', 'hls',
            '-hls_playlist_type', 'vod', '-hls_time', '2', '-hls_segment_type', 'fmp4',
            '-hls_fmp4_init_filename', 'audio.mp4', '-hls_segment_filename', 'audio%02d.cmfa',
            'audio.m3u8', cwd=root)
    for variant in ('low', 'high'):
        (root / f'{variant}-master.m3u8').write_text(
            '#EXTM3U\n#EXT-X-VERSION:7\n'
            '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="Tone",DEFAULT=YES,'
            'AUTOSELECT=YES,URI="audio.m3u8"\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=1000000,CODECS="avc1.64001e,mp4a.40.2",AUDIO="aac"\n'
            f'{variant}.m3u8\n', encoding='ascii')


@contextmanager
def upstream(root, *, delayed=False):
    pairs = []
    blocked = Event()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def respond(self, data, kind, status=200, grant=False):
            self.send_response(status)
            self.send_header('Content-Type', kind)
            self.send_header('Content-Length', str(len(data)))
            if grant:
                self.send_header('Set-Cookie', 'domand_bid=fixture-grant; '
                                 'Domain=.domand.nicovideo.jp; Path=/; Max-Age=120; Secure')
            self.end_headers()
            if self.command != 'HEAD':
                try:
                    self.wfile.write(data)
                except (BrokenPipeError, ConnectionResetError):
                    pass

        def api(self, data, status=200, grant=False):
            self.respond(json.dumps({'meta': {'status': status}, 'data': data}).encode(),
                         'application/json', status, grant)

        def do_GET(self):
            request = urlsplit(self.path)
            if request.path == '/fixture/www.nicovideo.jp/api/watch/v3_guest/sm987650001':
                self.api({
                    'video': {'id': 'sm987650001', 'title': 'Synthetic'},
                    'client': {'watchTrackId': 'fixture'},
                    'media': {'domand': {
                        'videos': [{'id': key, 'isAvailable': True, 'qualityLevel': rank}
                                   for rank, key in enumerate(('low', 'high'), start=1)],
                        'audios': [{'id': 'aac', 'isAvailable': True, 'qualityLevel': 1}],
                        'accessRightKey': 'fixture-key'}},
                    'comment': {'nvComment': {'server': 'https://public.nvcomment.nicovideo.jp',
                                              'threadKey': 'thread', 'params': {'targets': []}}},
                })
                return
            prefix = '/fixture/delivery.domand.nicovideo.jp/'
            if not request.path.startswith(prefix) or self.headers.get('Cookie') != 'domand_bid=fixture-grant':
                self.send_error(403)
                return
            name = request.path.removeprefix(prefix)
            if name not in files:
                self.send_error(404)
                return
            if delayed and name.endswith('-master.m3u8'):
                blocked.set()
                time.sleep(3)
            self.respond(files[name], 'application/vnd.apple.mpegurl' if name.endswith('.m3u8') else 'video/mp4')

        do_HEAD = do_GET

        def do_POST(self):
            assert urlsplit(self.path).path == '/fixture/nvapi.nicovideo.jp/v1/watch/sm987650001/access-rights/hls'
            assert self.headers['X-Access-Right-Key'] == 'fixture-key'
            selection = json.loads(self.rfile.read(int(self.headers['Content-Length'])))['outputs']
            [[variant, audio]] = selection
            assert variant in ('low', 'high') and audio == 'aac'
            pairs.append(variant)
            self.api({'contentUrl': f'https://delivery.domand.nicovideo.jp/{variant}-master.m3u8'
                                    '?ticket=fixture-signed-query'}, 201, True)

    files = {file.name: file.read_bytes() for file in root.iterdir() if file.is_file()}
    with ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield server.server_port, pairs, blocked
        finally:
            server.shutdown()
            thread.join()


def video_reference(ffmpeg, master):
    decoded = command(
        ffmpeg, '-nostdin', '-v', 'error', '-copyts', '-i', str(master), '-map', '0:v:0',
        '-vf', 'scale=640:360:force_original_aspect_ratio=decrease,pad=640:360:(ow-iw)/2:(oh-ih)/2,setsar=1',
        '-pix_fmt', 'rgba', '-enc_time_base:v', 'filter', '-fps_mode', 'passthrough',
        '-filter_threads', '1', '-threads:v', '1', '-f', 'framehash', '-hash', 'sha256', 'pipe:1',
        capture_output=True, encoding='utf-8',
    ).stdout
    base = next(Fraction(row.split(':')[1].strip()) for row in decoded.splitlines()
                if row.startswith('#tb '))
    packets = [row.split(',') for row in decoded.splitlines() if not row.startswith('#')]
    return [(int(int(row[2]) * base * 1_000_000), row[-1].strip()) for row in packets]


def verify_timing(ffmpeg, root, trace, *, separate_offset=False):
    refs = {quality: video_reference(ffmpeg, root / f'{quality}-master.m3u8')
            for quality in ('low', 'high')}
    audio = command(ffmpeg, '-nostdin', '-v', 'error', '-i', str(root / 'low-master.m3u8'),
                    '-map', '0:a:0', '-f', 's16le', '-ar', '48000', '-ac', '2', 'pipe:1',
                    capture_output=True).stdout
    samples = [left for left, _ in struct.iter_unpack('<hh', audio)]
    first_sound = next(index for index, left in enumerate(samples) if abs(left) > 300)
    ffprobe = ffmpeg.with_name('ffprobe' + ffmpeg.suffix)
    master = root / 'low-master.m3u8'
    first_frame = json.loads(command(
        ffprobe, '-v', 'error', '-select_streams', 'a:0', '-read_intervals', '%+#3',
        '-show_frames', '-show_entries', 'frame=pts_time', '-of', 'json', str(master),
        capture_output=True, encoding='utf-8',
    ).stdout)['frames'][0]
    audio_origin = int(Fraction(first_frame['pts_time']) * 1_000_000)
    if separate_offset:
        assert 220_000 <= audio_origin <= 235_000, audio_origin
    else:
        assert audio_origin == 0, audio_origin
    assert abs(Fraction(audio_origin, 1000) + Fraction(first_sound, 48) - 250) <= 25
    print(f'Independent audio start PTS: {audio_origin / 1000:.3f} ms')
    gaps = {b[0] - a[0] for a, b in zip(refs['low'], refs['low'][1:])}
    assert gaps == {50_000, 100_000}, gaps
    rows = [row.split() for row in trace.splitlines() if row != 'closed']
    linear = [(int(row[2]), row[3]) for row in rows if row[:2] in
              (['initial', 'video'], ['linear', 'video'])]
    assert linear == refs['low'], (
        len(linear), len(refs['low']), [pts for pts, _ in linear[:5]],
        [pts for pts, _ in refs['low'][:5]])
    audio_linear = [(int(row[2]), int(row[3]), row[5]) for row in rows if row[:2] in
                    (['initial', 'audio'], ['linear', 'audio'])]
    cursor = 0
    for pts, count, digest in audio_linear:
        assert abs(pts - audio_origin - cursor * 1_000_000 // 48000) <= 21
        assert sha256(audio[cursor * 4:(cursor + count) * 4]).hexdigest() == digest
        cursor += count
    assert cursor == len(samples)
    print(f'linear through EOS: {len(linear)} exact RGBA frames and PTS, {cursor} audio samples')
    for label, quality in [('initial', 'low'), ('seek', 'low'), ('quality', 'high'), ('tail', 'high')]:
        [[_, _, start, end, duration]] = [row for row in rows if row[:2] == [label, 'span']]
        start, end, duration = map(int, (start, end, duration))
        expected = [(pts, digest) for pts, digest in refs[quality] if start <= pts < end]
        actual = [(int(row[2]), row[3]) for row in rows if row[:2] == [label, 'video']]
        assert actual == expected and actual, (label, actual, expected)
        [[_, _, audio_pts, count, audible, digest]] = [row for row in rows if row[:2] == [label, 'audio']]
        audio_pts, count, audible = map(int, (audio_pts, count, audible))
        first = max(0, ((start - audio_origin) * 48 + 999) // 1000)
        last = min(len(samples), ((end - audio_origin) * 48 + 999) // 1000)
        assert abs(max(start, audio_origin) - audio_pts) <= 21 and count == last - first, (label, audio_pts, count, start, end)
        assert sha256(audio[first * 4:last * 4]).hexdigest() == digest, label
        expected_sound = next(index for index in range(first, last) if abs(samples[index]) > 300)
        assert abs(audible - audio_origin - expected_sound * 1_000_000 // 48000) <= 21, (label, audible, expected_sound)
        if label == 'tail':
            assert end == duration and actual[-1] == refs[quality][-1]
        print(f'{label}: {len(actual)} exact RGBA frames and PTS, {count} audio samples, '
              f'first tone at {audible / 1000:.3f} ms')


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('probe', type=Path)
    parser.add_argument('ffmpeg', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    args.output.mkdir()
    ffmpeg = args.ffmpeg.resolve()
    probe = args.probe.resolve()
    for label, separated in (('signal-offset', False), ('track-offset', True)):
        folder = args.output / label
        folder.mkdir()
        media(ffmpeg, folder, separate_offset=separated)
        with upstream(folder) as (port, pairs, _):
            result = subprocess.run([str(probe), str(ffmpeg), str(port)],
                                    capture_output=True, timeout=100, encoding='utf-8')
            assert pairs == ['low', 'high'], pairs
        assert 'fixture-signed-query' not in result.stdout + result.stderr
        assert 'fixture-grant' not in result.stdout + result.stderr
        assert result.returncode == 0, result.stderr
        assert result.stdout.rstrip().endswith('closed')
        print(label)
        verify_timing(ffmpeg, folder, result.stdout, separate_offset=separated)
    missing = args.output.resolve() / ('ffmpeg.exe' if os.name == 'nt' else 'ffmpeg')
    unavailable = subprocess.run([str(probe), str(missing), 'check'], capture_output=True,
                                 timeout=10, encoding='utf-8')
    assert unavailable.returncode != 0 and '見つかりません' in unavailable.stderr
    shutil.copyfile(probe, missing)
    if os.name != 'nt':
        missing.chmod(0o700)
    sibling_missing = subprocess.run([str(probe), str(missing), 'check'], capture_output=True,
                                     timeout=10, encoding='utf-8')
    assert sibling_missing.returncode != 0 and '同じフォルダー' in sibling_missing.stderr
    sibling = missing.with_name('ffprobe' + missing.suffix)
    shutil.copy2(missing, sibling)
    incompatible = subprocess.run([str(probe), str(missing), 'check'], capture_output=True,
                                  timeout=10, encoding='utf-8')
    assert incompatible.returncode != 0 and '起動できません' in incompatible.stderr
    missing.unlink()
    sibling.unlink()
    with upstream(args.output / 'signal-offset', delayed=True) as (port, pairs, blocked):
        cancelled = command(probe, str(ffmpeg), str(port), 'cancel', capture_output=True,
                            encoding='utf-8')
        assert blocked.is_set() and pairs == ['low']
    verb, elapsed_ms = cancelled.stdout.split()
    assert verb == 'closed' and int(elapsed_ms) < 1800, cancelled.stdout
    print(f'Cancelled a child blocked on fixture HTTP and joined it in {elapsed_ms} ms')
    print('Unavailable, missing sibling, and incompatible executable paths passed')


if __name__ == '__main__':
    main()
