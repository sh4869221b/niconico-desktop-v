"""Independent FFmpeg and paced virtual ALSA verification for --split-vod-player."""

from argparse import ArgumentParser
from array import array
from bisect import bisect_right
from contextlib import contextmanager
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
from threading import Thread
import time

import numpy as np
from verify import TRACKS, generate, oracle

TESTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TESTS / 'incremental'))
from smoke import close_window, display
from capture_pcm import capture, rows

RATE = 48000
PERIOD = 1024
BYTES = 2 * 4


@contextmanager
def fixture_server(folder, delayed, cut):
    files = {p.name: p.read_bytes() for p in folder.iterdir() if p.is_file()}
    requests = []

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            name = self.path.removeprefix('/')
            if name not in files:
                self.send_error(404)
                return
            payload = files[name]
            requested = time.monotonic_ns()
            if name == delayed:
                time.sleep(.65)
            self.send_response(200)
            self.send_header('Content-Length', str(len(payload)))
            self.end_headers()
            sent = payload[:len(payload) // 2] if name == cut else payload
            try:
                self.wfile.write(sent)
            except OSError:
                pass
            requests.append((name, requested, time.monotonic_ns(), len(payload), len(sent)))

    server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield server.server_port, requests
    finally:
        server.shutdown()
        server.server_close()
        thread.join()


def rgba_reference(raw):
    width, height = 640, 360
    luma = width * height
    chroma = luma // 4
    result = []
    for offset in range(0, len(raw), luma + 2 * chroma):
        source = np.frombuffer(raw, dtype=np.uint8, count=luma + 2 * chroma, offset=offset).astype(np.int32)
        y = (source[:luma].reshape(height, width) - 16) * 298
        cb = source[luma:luma + chroma].reshape(height // 2, width // 2).repeat(2, 0).repeat(2, 1) - 128
        cr = source[luma + chroma:].reshape(height // 2, width // 2).repeat(2, 0).repeat(2, 1) - 128
        rgba = np.empty((height, width, 4), np.uint8)
        rgba[:, :, 0] = ((y + 409 * cr + 128) >> 8).clip(0, 255)
        rgba[:, :, 1] = ((y - 100 * cb - 208 * cr + 128) >> 8).clip(0, 255)
        rgba[:, :, 2] = ((y + 516 * cb + 128) >> 8).clip(0, 255)
        rgba[:, :, 3] = 255
        result.append(sha256(rgba.tobytes()).hexdigest())
    return result


def reference(args, fixture, streams, output):
    _, points, video = oracle(streams['video'], 'video', TRACKS['video'][2])
    _, _, expected = oracle(streams['audio'], 'audio', RATE)
    subprocess.run([args.probe, fixture, output], check=True)
    actual = (output / 'audio.s16le').read_bytes()
    a = np.frombuffer(actual, np.dtype('<i2')).astype(np.int32)
    b = np.frombuffer(expected, np.dtype('<i2')).astype(np.int32)
    assert len(a) == len(b) and np.max(np.abs(a - b)) <= 1
    pcm = array('f', (sample * (0.75 / 32768) for sample in a)).tobytes()
    return list(zip([p * RATE // 30 for p in points], rgba_reference(video))), pcm


def measure_audio(folder, source, lead, played):
    # A deliberate lead is accounted for by the callback cursor and the source
    # origin. Its all-zero samples are indistinguishable from device startup.
    observed = (folder / 'backend.pcm').read_bytes()
    assert observed == (folder / 'captured.pcm').read_bytes()
    timestamps = rows(folder / 'backend.tsv')
    assert all(wanted == got == PERIOD for _, _, wanted, got in timestamps)
    assert len(observed) == len(timestamps) * PERIOD * BYTES
    media_frames = played - lead
    assert 0 < media_frames <= len(source) // BYTES
    source = source[:media_frames * BYTES]
    zero = bytes(PERIOD * BYTES)
    matched = []
    zeros = []
    cursor = 0
    for index, (_, end, _, _) in enumerate(timestamps):
        block = observed[index * len(zero):(index + 1) * len(zero)]
        if block == zero:
            zeros.append(index)
            continue
        remaining = min(len(zero), len(source) - cursor)
        assert remaining > 0 and block == source[cursor:cursor + remaining].ljust(len(zero), b'\0')
        cursor += remaining
        matched.append((index, end, lead + cursor // BYTES))
    assert cursor == len(source)
    first, *_, last = matched
    assert first[0] >= lead // PERIOD
    return dict(pcm_frames=media_frames, intentional_lead_frames=lead,
                leading_zero_periods=first[0], trailing_zero_periods=len(timestamps) - last[0] - 1,
                interior_zero_periods=sum(first[0] < i < last[0] for i in zeros),
                virtual_clock=[(end, content) for _, end, content in matched])


def run_trial(args, name, display_name, fixture, refs, pcm, delay=None, cut=None, lead=0):
    folder = args.output / name
    folder.mkdir()
    with fixture_server(fixture, delay, cut) as (port, requests), capture(folder, RATE, 'paced') as alsa:
        env = dict(os.environ, DISPLAY=display_name, LIBGL_ALWAYS_SOFTWARE='1', LP_NUM_THREADS='2',
                   NICONICO_UI_FONT=str(args.font), ALSA_CONFIG_PATH=str(alsa),
                   LD_PRELOAD=str(args.output / 'backend.so'), NICO_PACED_RATE=str(RATE),
                   NICO_BACKEND_PCM=str(folder / 'backend.pcm'), NICO_BACKEND_TIMES=str(folder / 'backend.tsv'),
                   XDG_CONFIG_HOME=str(folder / 'config'), XDG_CACHE_HOME=str(folder / 'cache'),
                   XDG_DATA_HOME=str(folder / 'data'))
        with (folder / 'player.log').open('w') as log:
            begin = time.monotonic_ns()
            proc = subprocess.Popen(['stdbuf', '-oL', args.player, '--split-vod-player', str(port)],
                                    env=env, stdout=log, stderr=subprocess.STDOUT,
                                    stdin=subprocess.DEVNULL)
            try:
                marker = '取得・復号エラー' if cut else '再生完了'
                deadline = time.monotonic() + 22
                while marker not in (folder / 'player.log').read_text(errors='replace'):
                    assert time.monotonic() < deadline and proc.poll() is None, (name, folder / 'player.log')
                    time.sleep(.015)
                # The last consumed callback is asynchronously written to ALSA.
                time.sleep(.55 if cut else .12)
                window = subprocess.check_output(['xdotool', 'search', '--onlyvisible', '--name',
                                                  'Niconico Desktop V'], env=env, text=True, timeout=5)
                close_window(display_name, window.splitlines()[0])
                assert proc.wait(timeout=8) == 0
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()

    events = [line.split() for line in (folder / 'player.log').read_text().splitlines()
              if line.startswith('split ')]
    pictures = [e[2:] for e in events if e[1] == 'picture']
    got = [(int(at), digest) for at, _, _, _, digest in pictures]
    expected = refs[:24] if cut == 'video1.m4s' else refs
    skipped = [int(e[2]) for e in events if e[1] == 'skip']
    by_pts = dict(expected)
    assert got and all(by_pts.get(at) == digest for at, digest in got)
    assert [at for at, _ in got] == sorted(at for at, _ in got)
    assert sorted([at for at, _ in got] + skipped) == [at for at, _ in expected]
    if args.require_complete_images:
        assert not skipped, (name, skipped)
    origin, video_start, audio_start = map(int, next(e[2:] for e in events if e[1] == 'origin'))
    assert video_start == origin and audio_start == origin + lead
    played = int(next(e[2] for e in events if e[1] == 'closed'))
    assert played == (38400 if cut else len(pcm) // BYTES + lead)
    audio = measure_audio(folder, pcm, lead, played)
    clock = audio.pop('virtual_clock')
    times = [end for end, _ in clock]
    lag_callback = []
    lag_backend = []
    for at, end, read, uploaded, _ in pictures:
        at, end, read, uploaded = map(int, (at, end, read, uploaded))
        lag_callback.append((origin + read - at) / 48)
        i = bisect_right(times, uploaded) - 1
        if i >= 0:
            lag_backend.append((origin + clock[i][1] - at) / 48)
    first_at = int(pictures[0][3])
    start, _ = map(int, next(e[2:] for e in events if e[1] == 'start'))
    report = dict(name=name, frames=len(pictures), expected_images=len(expected), skipped_pts=skipped,
                  first_image_ms=(first_at - begin) / 1e6,
                  first_pcm_ms=(clock[0][0] - begin) / 1e6,
                  av_callback_ms=[float(x) for x in np.percentile(lag_callback, [50, 95, 100])],
                  av_backend_ms=[float(x) for x in np.percentile(lag_backend, [50, 95, 100])],
                  **audio)
    if not cut:
        eof, end, consumed_at_eof = map(int, next(e[2:] for e in events if e[1] == 'eof'))
        assert end == origin + played
        assert max(first_at, start, clock[0][0]) < eof
        assert 0 < consumed_at_eof < played
        report['worker_eof_ms'] = (eof - begin) / 1e6
    else:
        assert any(e[1] == 'error' for e in events) and not any(e[1] == 'eof' for e in events)
    held, high_pcm = map(int, next(e[2:] for e in events if e[1] == 'budget'))
    assert 0 < held <= 12 and 0 < high_pcm <= 230400
    report.update(max_pictures=held, max_pcm_frames=high_pcm)
    if delay:
        assert audio['interior_zero_periods'] > 0
    report['inserted_silence_ms'] = audio['interior_zero_periods'] * PERIOD / 48
    (folder / 'requests.json').write_text(json.dumps(requests, indent=2))
    (folder / 'result.json').write_text(json.dumps(report, indent=2))
    print(json.dumps(report), flush=True)


def main():
    parser = ArgumentParser(description=__doc__)
    for name in ('player', 'probe', 'font', 'output'):
        parser.add_argument('--' + name, type=Path, required=True)
    parser.add_argument('--case', choices=['normal', 'delay', 'delay-video', 'cut', 'offset', 'long'], action='append')
    parser.add_argument('--require-complete-images', action='store_true',
                        help='also fail if the render thread misses any upload deadline')
    args = parser.parse_args()
    for name in ('player', 'probe', 'font', 'output'):
        setattr(args, name, getattr(args, name).resolve())
    args.output.mkdir()
    fixture = args.output / 'fixture'
    fixture.mkdir()
    streams = generate(fixture)
    frames, pcm = reference(args, fixture, streams, args.output / 'oracle')
    subprocess.run(['gcc', '-O2', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC',
                    '-o', args.output / 'backend.so', TESTS / 'audio_gap' / 'trace_backend.c',
                    '-ldl'], check=True)
    with display(args.output) as display_name:
        for name in args.case or ('normal', 'delay', 'delay-video', 'cut', 'offset', 'long'):
            if name == 'long':
                long_fixture = args.output / 'long-fixture'
                long_fixture.mkdir()
                long_streams = generate(long_fixture, long=True)
                long_frames, long_pcm = reference(args, long_fixture, long_streams, args.output / 'oracle-long')
                run_trial(args, name, display_name, long_fixture, long_frames, long_pcm)
            elif name == 'offset':
                for path in fixture.glob('audio*.m4s'):
                    data = bytearray(path.read_bytes())
                    field = data.index(b'tfdt') + 8
                    struct.pack_into('>Q', data, field, struct.unpack_from('>Q', data, field)[0] + PERIOD)
                    path.write_bytes(data)
                try:
                    run_trial(args, name, display_name, fixture, frames, pcm, lead=PERIOD)
                finally:
                    for path in fixture.glob('audio*.m4s'):
                        data = bytearray(path.read_bytes())
                        field = data.index(b'tfdt') + 8
                        struct.pack_into('>Q', data, field, struct.unpack_from('>Q', data, field)[0] - PERIOD)
                        path.write_bytes(data)
            else:
                run_trial(args, name, display_name, fixture, frames, pcm,
                          delay={'delay': 'audio1.m4s', 'delay-video': 'video1.m4s'}.get(name),
                          cut='video1.m4s' if name == 'cut' else None)


if __name__ == '__main__':
    main()
