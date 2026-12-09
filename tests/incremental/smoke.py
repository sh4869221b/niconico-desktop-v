"""Opt-in Linux Xvfb/virtual ALSA integration test for --loopback-player."""
import argparse
from array import array
from contextlib import contextmanager
import ctypes as c
import json
import os
from pathlib import Path
import re
import select
import subprocess
import sys
from threading import Condition, Thread
import time

from fixture import FixtureServer, SEGMENTS, generate

AUDIO_GAP = Path(__file__).resolve().parents[1] / 'audio_gap'
sys.path.insert(0, str(AUDIO_GAP))
from capture_pcm import capture, compare_blocks, rows

RATE = 48000
PAGE_NS = 1_600_000_000
PAGE_FRAMES = 76800
BLOCK_BYTES = 1024 * 2 * 4


@contextmanager
def display(folder):
    # -displayfd allocates a free display, so concurrent runs cannot share UI input.
    read_fd, write_fd = os.pipe()
    with (folder / 'xvfb.log').open('wb') as log:
        try:
            server = subprocess.Popen(['Xvfb', '-displayfd', str(write_fd), '-screen', '0',
                                       '1280x800x24', '-nolisten', 'tcp', '-noreset'],
                                      pass_fds=(write_fd,), stdout=log, stderr=log)
        finally:
            os.close(write_fd)
        try:
            if not select.select([read_fd], [], [], 10)[0]:
                raise RuntimeError('Xvfb startup timed out')
            number = os.read(read_fd, 32).decode().strip()
            if not number.isdecimal():
                raise RuntimeError('Xvfb did not return a display number')
            yield ':' + number
        finally:
            os.close(read_fd)
            server.terminate()
            server.wait(timeout=10)


def close_window(name, window):
    # A bare Xvfb has no window manager. Deliver WM_DELETE_WINDOW ourselves.
    class Message(c.Structure):
        _fields_ = [('type', c.c_int), ('serial', c.c_ulong), ('send', c.c_int),
                    ('display', c.c_void_p), ('window', c.c_ulong), ('atom', c.c_ulong),
                    ('format', c.c_int), ('data', c.c_long * 5)]

    x = c.CDLL('libX11.so.6')
    x.XOpenDisplay.argtypes = [c.c_char_p]
    x.XOpenDisplay.restype = c.c_void_p
    x.XInternAtom.argtypes = [c.c_void_p, c.c_char_p, c.c_int]
    x.XInternAtom.restype = c.c_ulong
    x.XSendEvent.argtypes = [c.c_void_p, c.c_ulong, c.c_int, c.c_long, c.c_void_p]
    x.XCloseDisplay.argtypes = [c.c_void_p]
    connection = x.XOpenDisplay(name.encode())
    if not connection:
        raise RuntimeError('cannot connect to test X server')
    try:
        event = (c.c_long * 24)()
        msg = Message.from_buffer(event)
        msg.type, msg.window, msg.format = 33, int(window), 32
        msg.atom = x.XInternAtom(connection, b'WM_PROTOCOLS', 0)
        msg.data[0] = x.XInternAtom(connection, b'WM_DELETE_WINDOW', 0)
        if not x.XSendEvent(connection, msg.window, 0, 0, c.byref(event)):
            raise RuntimeError('could not send WM_DELETE_WINDOW')
    finally:
        x.XCloseDisplay(connection)


class Player:
    def __init__(self, proc, env, folder):
        self.proc, self.env, self.folder = proc, env, folder
        self.events = []
        self.cv = Condition()
        self.window = None
        self.peak_kib = 0
        self.trace_segment = None
        self.rss_by_segment = {}
        self.thread = Thread(target=self.read_trace, daemon=True)
        self.thread.start()

    def read_trace(self):
        with (self.folder / 'player.log').open('w') as log:
            for line in self.proc.stdout:
                log.write(line)
                log.flush()
                fields = line.rstrip().split()
                if len(fields) < 3 or fields[0] != 'stream':
                    continue
                with self.cv:
                    self.events.append((time.monotonic(), fields[1], int(fields[2]), fields[3:]))
                    if fields[1] == 'picture':
                        self.trace_segment = int(fields[3])
                    self.cv.notify_all()
        with self.cv:
            self.cv.notify_all()

    def wait(self, kind, predicate=lambda gen, data: True, *, since=0, timeout=15):
        deadline = time.monotonic() + timeout
        with self.cv:
            while True:
                for stamp, event, gen, data in self.events:
                    if stamp >= since and event == kind and predicate(gen, data):
                        return stamp, gen, data
                left = deadline - time.monotonic()
                if left <= 0 or self.proc.poll() is not None:
                    raise RuntimeError(f'{kind} timed out or player exited; last events {self.events[-6:]}')
                self.cv.wait(min(.2, left))
                try:
                    info = Path(f'/proc/{self.proc.pid}/status').read_text()
                    self.peak_kib = max(self.peak_kib, int(re.search(r'VmHWM:\s+(\d+)', info)[1]))
                    if self.trace_segment is not None:
                        rss = int(re.search(r'VmRSS:\s+(\d+)', info)[1])
                        self.rss_by_segment[self.trace_segment] = max(
                            self.rss_by_segment.get(self.trace_segment, 0), rss)
                except (FileNotFoundError, TypeError):
                    pass

    def window_id(self):
        if self.window is None:
            result = subprocess.check_output(['xdotool', 'search', '--sync', '--onlyvisible',
                                              '--name', 'Niconico Desktop V'], env=self.env,
                                             text=True, timeout=10)
            self.window = result.strip().splitlines()[0]
        return self.window

    def click(self, x, y):
        window = self.window_id()
        stamp = time.monotonic()
        subprocess.run(['xdotool', 'windowfocus', window, 'mousemove', '--window', window,
                        str(x), str(y), 'click', '1'], env=self.env, check=True, timeout=4)
        return stamp


@contextmanager
def player(args, name, folder, server):
    folder.mkdir()
    with capture(folder, RATE, 'paced') as alsa:
        preloads = (args.output / 'backend.so', *getattr(args, 'test_preload', ()))
        env = dict(os.environ, DISPLAY=name, LIBGL_ALWAYS_SOFTWARE='1', LP_NUM_THREADS='2',
                   NICONICO_UI_FONT=str(args.font), ALSA_CONFIG_PATH=str(alsa),
                   LD_PRELOAD=':'.join(map(str, preloads)), NICO_PACED_RATE=str(RATE),
                   NICO_BACKEND_PCM=str(folder / 'backend.pcm'),
                   NICO_BACKEND_TIMES=str(folder / 'backend.tsv'), XDG_CONFIG_HOME=str(folder/'config'),
                   XDG_CACHE_HOME=str(folder/'cache'), XDG_DATA_HOME=str(folder/'data'))
        proc = subprocess.Popen(['stdbuf', '-oL', args.player, '--loopback-player', str(server.port)],
                                env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, errors='replace', stdin=subprocess.DEVNULL)
        app = Player(proc, env, folder)
        try:
            yield app
            close_window(name, app.window_id())
            if proc.wait(timeout=6) != 0:
                raise RuntimeError('player failed during close')
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
            app.thread.join(2)
            (folder/'requests.json').write_text(json.dumps([r.__dict__ for r in server.requests], indent=2))


def check_pcm(oracle, folder):
    pcm = array('h')
    pcm.frombytes(oracle.read_bytes())
    if sys.byteorder != 'little':
        pcm.byteswap()
    if len(pcm) != SEGMENTS * PAGE_FRAMES * 2:
        raise ValueError('oracle must contain 32 seconds of signed 16-bit stereo at 48 kHz')
    floats = array('f', (sample * (0.75 / 32768) for sample in pcm))
    if sys.byteorder != 'little':
        floats.byteswap()
    backend = (folder/'backend.pcm').read_bytes()
    if backend != (folder/'captured.pcm').read_bytes():
        raise AssertionError('virtual ALSA file differs from accepted backend writes')
    writes = rows(folder/'backend.tsv')
    assert writes and all(want == got == 1024 for _, _, want, got in writes)
    assert len(writes) * BLOCK_BYTES == len(backend)
    lead, tail, gaps, waiting, missing = compare_blocks(floats.tobytes(), backend, BLOCK_BYTES)
    assert not gaps and not waiting and not missing, (gaps, waiting, missing)
    return dict(frames=len(pcm)//2, leading_blocks=lead, trailing_blocks=tail)


def normal(args, name, fixture):
    folder = args.output/'normal'
    with FixtureServer(fixture, gated=[SEGMENTS-1]) as server, player(args, name, folder, server) as app:
        first, gen, _ = app.wait('picture', lambda _, d: d[:2] == ['0', '0'])
        assert not any(r.segment == SEGMENTS-1 for r in server.requests)
        # Hold the last response until its GET and the first picture of the active GOP.
        # A separate interaction test holds a response all the way to starvation.
        app.wait('picture', lambda g, d: g == gen and d[:2] == ['17', '0'], timeout=45)
        assert server.wait_requested(19, timeout=8)
        server.release(19)
        app.wait('stage', lambda g, d: g == gen and d == [str(SEGMENTS*PAGE_NS), '再生完了'])
        # The final callback has consumed its media; allow the ALSA thread to
        # submit that last filled period before the test closes the window.
        time.sleep(3 * 1024 / RATE)
        pictures = [(stamp, *map(int, d)) for stamp, k, g, d in app.events if k == 'picture' and g == gen]
        assert [(s, i) for _, s, i, _ in pictures] == [(s, i) for s in range(SEGMENTS) for i in range(4)]
        assert all(s*PAGE_NS+i*PAGE_NS//4 <= pos < s*PAGE_NS+(i+1)*PAGE_NS//4 for _,s,i,pos in pictures)
        requests = [r for r in server.requests if r.segment is not None]
        assert [r.segment for r in requests] == list(range(SEGMENTS))
        for request in requests[3:]:
            # Three slots allow current plus two future segments. Before GET n,
            # segment n-3 must already have displayed its last picture.
            assert request.started >= pictures[(request.segment-3)*4+3][0], request
        ready = [list(map(int, d)) for _, k, g, d in app.events if k == 'ready' and g == gen]
        assert [r[0] for r in ready] == list(range(SEGMENTS))
        assert max(r[1] for r in ready) <= 12 and 0 < max(r[2] for r in ready) <= PAGE_FRAMES*3
        metrics = dict(segments=len(ready), pictures=len(pictures), high_pcm=max(r[2] for r in ready),
                       high_pictures=max(r[1] for r in ready), rss_hwm_kib=app.peak_kib,
                       sampled_peak_rss_kib_by_segment=app.rss_by_segment,
                       first_get_to_first_picture_s=first-requests[0].started,
                       first_picture_to_last_get_s=requests[-1].started-first,
                       first_picture_to_last_response_s=requests[-1].finished-first)
    metrics.update(check_pcm(args.oracle, folder))
    (folder/'metrics.json').write_text(json.dumps(metrics, indent=2))
    print('normal', metrics, flush=True)


def verify_b_picture(fixture, screenshot, index):
    # Offline oracle. The player has exited before the external decoder starts.
    from PIL import Image, ImageChops

    clip = (fixture/'init.mp4').read_bytes() + (fixture/'seg0.m4s').read_bytes()
    result = subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-i', 'pipe:0',
                             '-map','0:v:0','-threads:v','1','-pix_fmt','yuv420p',
                             '-fps_mode','passthrough','-f','rawvideo','pipe:1'],
                            input=clip, stdout=subprocess.PIPE, check=True)
    width, height = 640, 360
    plane = width * height
    assert len(result.stdout) == 4 * plane * 3 // 2
    image = Image.open(screenshot).convert('RGB')
    assert image.size == (1050,560)
    # Interior of the native video rectangle at the fixed default Xvfb DPI.
    crop = (57,94,700,455)
    actual = image.crop(crop)
    scores = []
    for number in (1, 2):
        off = number * plane * 3 // 2
        rgba = bytearray()
        for y in range(height):
            for x in range(width):
                lum = 298*(result.stdout[off+y*width+x] - 16)
                chroma = (y//2)*(width//2)+x//2
                cb = result.stdout[off+plane+chroma]-128
                cr = result.stdout[off+plane+plane//4+chroma]-128
                for channel in (lum + 409*cr, lum - 100*cb - 208*cr, lum + 516*cb):
                    rgba.append(max(0,min(255,(channel+128)>>8)))
        expected = Image.frombytes('RGB',(width,height),bytes(rgba)).resize(
            actual.size, Image.Resampling.NEAREST)
        different = ImageChops.difference(actual,expected)
        pixels = different.tobytes()
        scores.append(sum(red == green == blue == 0 for red, green, blue in
                          zip(pixels[::3], pixels[1::3], pixels[2::3])) /
                      (actual.width*actual.height))
    assert scores[index-1] > .97 and scores[index-1] - scores[2-index] > .10, scores
    return scores


def interactions(args, name, fixture):
    folder = args.output/'interactions'
    with FixtureServer(fixture, gated=[1, 2], delays={1: .12}) as server, player(args, name, folder, server) as app:
        _, gen, _ = app.wait('picture', lambda _, d: d[:2] == ['0','1'])
        stamp = app.click(60, 520)
        _, _, paused = app.wait('stage', lambda g,d: g == gen and d[1] == '一時停止', since=stamp)
        time.sleep(.55)
        stamp = app.click(60, 520)
        _, _, resumed = app.wait('stage', lambda g,d: g == gen and d[1] == '再生中', since=stamp)
        assert 0 <= int(resumed[0])-int(paused[0]) < 120_000_000
        app.wait('stage', lambda g,d: g == gen and d == [str(PAGE_NS), 'バッファリング'],
                 since=stamp, timeout=5)
        server.release(1)
        app.wait('picture', lambda g,d: g == gen and d[:2] == ['1','0'])
        app.wait('stage', lambda g,d: g == gen and d[1] == '再生中' and int(d[0]) >= PAGE_NS)
        assert server.wait_requested(2, timeout=5)
        _, _, stalled = app.wait('stage', lambda g,d: g == gen and d[1] == 'バッファリング'
                                 and int(d[0]) >= PAGE_NS*2, timeout=5)
        assert int(stalled[0]) == PAGE_NS*2
        # Seek while the obsolete generation still awaits the gated HTTP request.
        stamp = app.click(450, 479)
        server.release(2)
        app.wait('stale', lambda g,d: g == gen, since=stamp)
        _, seeking, state = app.wait('stage', lambda g,d: g > gen and d[1] == 'バッファリング',
                                     since=stamp)
        _, newer, pic = app.wait('picture', lambda g,d: g == seeking, since=stamp)
        assert int(pic[0]) == int(state[0]) // PAGE_NS and int(pic[0]) > 2, (state, pic)
        assert not any(k == 'picture' and g == gen and int(d[0]) >= 2 for _,k,g,d in app.events)
        stamp = app.click(60, 520)
        app.wait('stage', lambda g,d: g == newer and d[1] == '一時停止', since=stamp)
        # Choose a seek into the reference-B picture (second in presentation order).
        # Refine via the trace since font metrics determine the slider's left edge.
        x = 650
        for _ in range(4):
            stamp = app.click(x, 479)
            _, newer, pic = app.wait('picture', lambda g,d: g > newer, since=stamp)
            seg, index, ns = map(int, pic)
            if index == 1:
                break
            target = seg*PAGE_NS + 600_000_000
            x += round((target-ns)*940/(SEGMENTS*PAGE_NS))
        assert index == 1 and seg > 2, pic
        time.sleep(.12)
        subprocess.run(['import', '-window', app.window_id(), str(folder/'reference-b.png')],
                       check=True, env=app.env, timeout=6)
        assert not any(k == 'picture' and g == newer and d != pic for _, k,g,d in app.events)
    scores = verify_b_picture(fixture, folder/'reference-b.png', index)
    metrics = dict(reference_b_pixel_match=scores[0], adjacent_b_pixel_match=scores[1],
                   paused_seek_ns=ns, paused_seek_segment=seg, paused_picture=index,
                   recovered_boundary_ns=PAGE_NS, stale_boundary_ns=2*PAGE_NS)
    (folder/'metrics.json').write_text(json.dumps(metrics, indent=2))
    print('reference B / adjacent B pixel match:', scores, flush=True)
    print('interactions: delayed boundary, pause/resume, stale fetch and paused B seek passed', flush=True)


def retry(args, name, fixture):
    folder = args.output/'retry'
    with FixtureServer(fixture, truncate_first=[0]) as server, player(args, name, folder, server) as app:
        _, gen, _ = app.wait('error')
        app.wait('stage', lambda g,d: g == gen and d[1] == '取得・復号エラー')
        stamp = app.click(60, 520)
        app.wait('picture', lambda g,d: g > gen and d[:2] == ['0','0'], since=stamp)
        zero = [r for r in server.requests if r.segment == 0]
        assert len(zero) == 2 and zero[0].truncated and not zero[1].truncated
    print('retry: truncated segment rejected and GUI retry succeeded', flush=True)


def main():
    if not __debug__:
        raise RuntimeError('run with Python assertions enabled')
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ('player','font','oracle','output'):
        parser.add_argument('--'+key, type=Path, required=True)
    parser.add_argument('--fixture', type=Path, help='Reuse a synthetic fixture from fixture.py')
    parser.add_argument('--case', choices=('normal','interactions','retry'), action='append')
    args = parser.parse_args()
    for key in ('player','font','oracle','output'):
        setattr(args, key, getattr(args,key).resolve())
    if not os.access(args.player, os.X_OK) or not args.font.is_file():
        parser.error('the player must be executable and the font must exist')
    if (args.case is None or 'normal' in args.case) and (not args.oracle.is_file() or
            args.oracle.stat().st_size != SEGMENTS*PAGE_FRAMES*4):
        parser.error('the normal case requires a complete raw 32-second stereo s16le oracle')
    args.output.mkdir()
    fixture = args.fixture or generate(args.output/'fixture').parent
    subprocess.run(['gcc', '-O2','-Wall','-Wextra','-Werror','-shared','-fPIC','-o',
                    args.output/'backend.so', AUDIO_GAP/'trace_backend.c','-ldl'], check=True)
    with display(args.output) as name:
        for case in args.case or ('normal','interactions','retry'):
            {'normal': normal, 'interactions': interactions, 'retry': retry}[case](args, name, fixture)


if __name__ == '__main__':
    main()
