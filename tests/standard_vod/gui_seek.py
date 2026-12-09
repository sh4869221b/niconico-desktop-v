"""Exercise the opt-in split VOD seek buttons with Xvfb and paced virtual ALSA."""

from argparse import ArgumentParser
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
from threading import Event, Lock, Thread
import time

import numpy as np

from gui_smoke import RATE, PERIOD, BYTES, TESTS, capture, close_window, display, rgba_reference, rows
from verify import generate, oracle

ORIGIN = 118400
END = 195200
POINTS = {'idr': 156800, 'b': 158400, 'aac': 169599, 'boundary': 169600, 'after': 169601}
BUTTONS = {'play': (85, 184), 'idr': (232, 184), 'b': (385, 184), 'retry': (545, 184),
           'aac': (110, 234), 'boundary': (310, 234), 'after': (510, 234)}
CASES = ('idr', 'b', 'aac', 'boundary', 'after', 'active', 'error', 'boundary-retry',
         'boundary-stale', 'paused')


@contextmanager
def seek_server(fixture, mode):
    files = {p.name: p.read_bytes() for p in fixture.iterdir() if p.is_file()}
    requested = []
    blocked = Event()
    release = Event()
    lock = Lock()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            name = self.path.removeprefix('/')
            if name not in files:
                self.send_error(404)
                return
            with lock:
                first_video = name == 'video1.m4s' and name not in requested
                target_seen = 'audio2.m4s' in requested
                requested.append(name)
                target_attempt = requested.count('audio2.m4s')
                stale_predecessor = (mode == 'boundary-stale' and name == 'audio1.m4s'
                                     and target_seen and not blocked.is_set())
                if stale_predecessor:
                    blocked.set()
            data = files[name]
            declared = len(data)
            if stale_predecessor:
                release.wait(8)
            if mode == 'boundary-retry' and name == 'audio2.m4s' and target_attempt == 2:
                data = data[:len(data) // 2]
            if first_video and mode == 'active':
                blocked.set()
                release.wait(8)
            if first_video and mode == 'error':
                # Valid HTTP framing and length, but the pinned bytes differ.
                data = data[:-1] + bytes([data[-1] ^ 1])
            try:
                self.send_response(200)
                self.send_header('Content-Length', str(declared))
                self.end_headers()
                self.wfile.write(data)
            except OSError:
                pass

    server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield server.server_port, requested, blocked, release
    finally:
        release.set()
        server.shutdown()
        server.server_close()
        thread.join()


def events(path):
    return [s.split()[1:] for s in path.read_text(errors='replace').splitlines()
            if s.startswith('splitseek ')]


def wait_for(log, proc, name, generation, predicate=lambda _: True):
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline and proc.poll() is None:
        for row in events(log):
            if row[:2] == [name, str(generation)] and predicate(row[2:]):
                return row[2:]
        time.sleep(.012)
    raise AssertionError((name, generation, proc.poll(), log))


def verify_audio(folder, records, expected, single_device, completed):
    raw = (folder / 'backend.pcm').read_bytes()
    if single_device:
        assert raw == (folder / 'captured.pcm').read_bytes()
    writes = rows(folder / 'backend.tsv')
    assert len(raw) == len(writes) * PERIOD * BYTES
    assert all(want == got == PERIOD for _, _, want, got in writes)
    block_bytes = PERIOD * BYTES
    zero = bytes(block_bytes)
    gain = 0.75 / 32768
    retired = [tuple(map(int, row[1:])) for row in records if row[0] == 'retired']
    start = 0
    result = {}
    for generation, until, consumed in retired:
        target = next(int(row[2]) for row in records if row[:2] == ['generation', str(generation)])
        offset = target - ORIGIN
        assert offset >= 0 and 0 <= consumed <= END - target
        source = expected[offset * 2:(offset + consumed) * 2]
        position = differences = maximum = zeros = 0
        first = None
        first_end = 0
        started = [int(row[2]) for row in records if row[:2] == ['start', str(generation)]]
        while start < len(writes) and writes[start][1] <= until:
            block = raw[start * block_bytes:(start + 1) * block_bytes]
            start += 1
            if block == zero:
                if position not in (0, len(source)):
                    zeros += 1
                continue
            assert started and writes[start - 1][0] >= started[0]
            size = min(PERIOD * 2, len(source) - position)
            assert size > 0 and block[size * 4:] == zero[size * 4:]
            actual = np.frombuffer(block[:size * 4], dtype='<f4').astype(np.float64) / gain
            assert np.all(actual == np.rint(actual))
            delta = np.abs(actual - source[position:position + size])
            assert np.max(delta) <= 1
            differences += int(np.count_nonzero(delta))
            maximum = max(maximum, int(np.max(delta)))
            position += size
            if first is None:
                first = start
                first_end = writes[start - 1][1]
        # At cancellation the Sokol ALSA thread may already have filled the
        # next callback block, and stop before its write. Bound that proven
        # in-flight block separately from the PCM the backend accepted.
        unsubmitted = consumed - position // 2
        assert 0 <= unsubmitted <= (0 if generation == completed else PERIOD)
        result[generation] = dict(pcm=position // 2, callback_frames=consumed,
                                  unsubmitted=unsubmitted, differ=differences, max_lsb=maximum,
                                  inserted_ms=zeros * PERIOD * 1000 / RATE,
                                  first_write_end_ns=first_end)
        if not started:
            assert consumed == 0 and first is None
    assert start == len(writes)
    return result


def verify_pictures(records, refs, completed):
    report = {}
    for _, generation, target, _, requested_ns in (r for r in records if r[0] == 'generation'):
        pictures = [row[2:] for row in records if row[:2] == ['picture', generation]]
        skips = [int(row[2]) for row in records if row[:2] == ['skip', generation]]
        held, pcm = next(tuple(map(int, row[2:])) for row in records if row[:2] == ['budget', generation])
        assert 0 <= held <= 12 and 0 <= pcm <= 230400
        pts = []
        for at, end, read, _, digest in pictures:
            at, end, read = map(int, (at, end, read))
            assert refs[at] == digest and at <= int(target) + read < end
            pts.append(at)
        assert pts == sorted(set(pts))
        known = [at for at in refs if at >= int(target)]
        assert all(at in known for at in pts + skips)
        if int(generation) == completed:
            assert pts and pts[0] == known[0] and sorted(pts + skips) == known
        report[int(generation)] = dict(
            video=len(pts), skips=len(skips), max_pictures=held, max_pcm=pcm,
            first_picture_ms=(int(pictures[0][3]) - int(requested_ns)) / 1e6 if pictures else None)
    return report


def trial(args, screen, fixture, refs, expected, mode):
    folder = args.output / mode
    folder.mkdir()
    log = folder / 'player.log'
    with seek_server(fixture, mode) as (port, requests, blocked, release), capture(folder, RATE, 'paced') as alsa:
        env = dict(os.environ, DISPLAY=screen, LIBGL_ALWAYS_SOFTWARE='1', LP_NUM_THREADS='2',
                   NICONICO_UI_FONT=str(args.font), ALSA_CONFIG_PATH=str(alsa),
                   LD_PRELOAD=str(args.output / 'backend.so'), NICO_PACED_RATE=str(RATE),
                   NICO_BACKEND_PCM=str(folder / 'backend.pcm'), NICO_BACKEND_TIMES=str(folder / 'backend.tsv'),
                   XDG_CONFIG_HOME=str(folder / 'config'), XDG_CACHE_HOME=str(folder / 'cache'),
                   XDG_DATA_HOME=str(folder / 'data'))
        with log.open('w') as output:
            proc = subprocess.Popen(['stdbuf', '-oL', args.player, '--split-vod-player', str(port),
                                     '--seek-fixture'], env=env, stdout=output, stderr=subprocess.STDOUT,
                                    stdin=subprocess.DEVNULL)
            try:
                window = subprocess.check_output(['xdotool', 'search', '--sync', '--onlyvisible', '--name',
                                                  'Niconico Desktop V'], env=env, text=True, timeout=10)
                window = window.splitlines()[0]
                def click(name):
                    subprocess.run(['xdotool', 'windowfocus', window, 'mousemove', '--window', window,
                                    *map(str, BUTTONS[name]), 'click', '1'],
                                   env=env, check=True, timeout=5)

                wait_for(log, proc, 'stage', 1, lambda p: p == ['0', '停止中'])
                if mode == 'active':
                    click('play')
                    wait_for(log, proc, 'start', 1)
                    assert blocked.wait(5)
                    click('b')
                    wait_for(log, proc, 'fetch', 2, lambda p: p == ['2', 'video1.m4s'])
                    release.set()
                    wait_for(log, proc, 'picture', 2, lambda p: int(p[2]) > 0)
                    click('b')
                    wait_for(log, proc, 'generation', 3, lambda p: p[:2] == ['158400', '1'])
                    completed = 3
                elif mode == 'boundary-stale':
                    click('boundary')
                    wait_for(log, proc, 'request', 2, lambda p: p == ['1', 'audio1.m4s'])
                    assert blocked.wait(5)
                    click('play')
                    assert not any(row[0] == 'start' for row in events(log))
                    click('after')
                    wait_for(log, proc, 'request', 3, lambda p: p == ['0', 'audio2.m4s'])
                    release.set()
                    completed = 3
                else:
                    if mode == 'paused':
                        click('play')
                        wait_for(log, proc, 'picture', 1, lambda p: int(p[2]) > 0)
                        click('play')
                        wait_for(log, proc, 'stage', 1, lambda p: p[-1] == '一時停止')
                    click({'error': 'idr', 'paused': 'after', 'boundary-retry': 'boundary'}.get(mode, mode))
                    if mode == 'boundary-retry':
                        wait_for(log, proc, 'retry-wait', 2, lambda p: p == ['2', 'audio2.m4s'])
                        assert not any(row[0] == 'start' for row in events(log))
                        click('retry')
                        wait_for(log, proc, 'retry-resume', 2, lambda p: p == ['2', 'audio2.m4s'])
                    if mode == 'error':
                        wait_for(log, proc, 'error', 2, lambda p: '検証済みシーク素材と一致しません' in p)
                        click('idr')
                        completed = 3
                    else:
                        completed = 2
                    wait_for(log, proc, 'stage', completed, lambda p: p == ['0', '停止中'])
                    time.sleep(.16)
                    assert not any(row[:2] == ['start', str(completed)] for row in events(log))
                    if mode != 'paused':
                        assert not (folder / 'backend.pcm').exists()
                    click('play')
                wait_for(log, proc, 'stage', completed, lambda p: p[-1] == '再生完了')
                time.sleep(.15)
                close_window(screen, window)
                assert proc.wait(timeout=8) == 0
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()

    records = events(log)
    audio = verify_audio(folder, records, expected, mode not in ('active', 'paused'), completed)
    video = verify_pictures(records, refs, completed)
    start = next(row for row in records if row[:2] == ['generation', str(completed)])
    expected_target = POINTS[{'active': 'b', 'error': 'idr', 'boundary-stale': 'after',
                              'boundary-retry': 'boundary', 'paused': 'after'}.get(mode, mode)]
    assert int(start[2]) == expected_target
    assert audio[completed]['pcm'] == END - expected_target
    fetches = [row[2:] for row in records if row[:2] == ['fetch', str(completed)]]
    assert all(g == str(completed) and uri != 'video0.m4s' for g, uri in fetches)
    if expected_target >= POINTS['boundary']:
        sequence = [row[2:] for row in records if row[:2] == ['request', str(completed)]]
        assert sequence == [['0', 'video1.m4s'], ['0', 'audio2.m4s'],
                            ['1', 'audio1.m4s'], ['2', 'audio2.m4s']]
        assert [row[2:] for row in records if row[:2] == ['preroll', str(completed)]] == [['1']]
    if mode == 'boundary-retry':
        assert requests.count('audio2.m4s') == 3
        assert requests.count('audio1.m4s') == 1
    if mode == 'boundary-stale':
        assert audio[2]['pcm'] == 0 and not any(row[:2] == ['picture', '2'] for row in records)
    if mode == 'paused':
        assert 0 < audio[1]['pcm'] < END - ORIGIN and start[3] == '0'
    if mode == 'active':
        assert 0 < audio[1]['pcm'] < END - ORIGIN and 0 < audio[2]['pcm'] < END - POINTS['b']
        assert requests.count('video1.m4s') == 3
    audio_start = next(int(row[2]) for row in records if row[:2] == ['start', str(completed)])
    first_pcm = audio[completed]['first_write_end_ns']
    report = dict(mode=mode, completed=completed, audio=audio, video=video,
                  selection_to_first_pcm_ms=(first_pcm - int(start[4])) / 1e6,
                  callback_start_to_first_pcm_ms=(first_pcm - audio_start) / 1e6)
    (folder / 'result.json').write_text(json.dumps(report, indent=2))
    print(json.dumps(report), flush=True)


def main():
    parser = ArgumentParser(description=__doc__)
    for name in ('player', 'font', 'output'):
        parser.add_argument('--' + name, type=Path, required=True)
    parser.add_argument('--case', choices=CASES, action='append')
    args = parser.parse_args()
    for key in ('player', 'font', 'output'):
        setattr(args, key, getattr(args, key).resolve())
    args.output.mkdir()
    fixture = args.output / 'fixture'
    fixture.mkdir()
    streams = generate(fixture)
    _, pts, yuv = oracle(streams['video'], 'video', 30)
    refs = dict(zip([p * 1600 for p in pts], rgba_reference(yuv)))
    _, _, pcm = oracle(streams['audio'], 'audio', RATE)
    assert len(pcm) // 4 == END - ORIGIN
    expected = np.frombuffer(pcm, dtype='<i2').astype(np.float64)
    subprocess.run(['gcc', '-O2', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC',
                    '-o', args.output / 'backend.so', TESTS / 'audio_gap/trace_backend.c',
                    '-ldl'], check=True)
    with display(args.output) as screen:
        for mode in args.case or CASES:
            trial(args, screen, fixture, refs, expected, mode)


if __name__ == '__main__':
    main()
