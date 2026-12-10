"""Exercise user-selected local split HLS in the official UI with original synthetic A/V."""

from argparse import ArgumentParser
from array import array
from contextlib import contextmanager
from hashlib import sha256
from itertools import groupby
import json
import os
from pathlib import Path
import shutil
import statistics
import struct
import subprocess
import time

import numpy as np

from gui_smoke import (BYTES, PERIOD, RATE, TESTS, capture, close_window, display, measure_audio,
                       process_sample, rgba_reference, rows)
from endurance_fixture import get_video
from fixture import retime_init
from verify import SOURCES, fragment, oracle, single_track_init, source_samples

SAMPLES = 1024


def video_source(count, fps, with_filler):
    if with_filler:
        source = SOURCES / 'earlier-b/48000'
        init = (source / 'init.mp4').read_bytes()
        gop = list(source_samples(source / 'seg0.m4s', 1, 1))
        assert len(gop) == 8
        # Preserve every original AVC byte. Add a separate legal type-12 NAL
        # and leave the encoded picture and strict CABAC checks intact.
        nal = b'\x0c\xff\xff\x80'
        tail = struct.pack('>I', len(nal)) + nal
        gop = [(data + tail, cto) for data, cto in gop]
        bias = 2  # Offset the original signed composition times exactly as in verify.py.
    else:
        init, gop = get_video()
        init = retime_init(init, fps)
        bias = 0
    assert count % len(gop) == 0
    return single_track_init(init, 1), gop * (count // len(gop)), len(gop), bias


def audio_source(count, left, right):
    duration = count * SAMPLES / RATE
    adts = subprocess.check_output([
        'ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i',
        f'aevalsrc=0.07*sin(2*PI*{left}*t)|0.04*sin(2*PI*{right}*t):s={RATE}:d={duration}:c=stereo',
        '-c:a', 'aac', '-profile:a', 'aac_low', '-b:a', '128k',
        '-aac_pns', '0', '-aac_tns', '0', '-aac_is', '0', '-threads:a', '1', '-f', 'adts', 'pipe:1',
    ])
    pos, units = 0, []
    while pos < len(adts):
        header = adts[pos:pos + 7]
        assert header[:2] == b'\xff\xf1' and header[2] >> 2 == 19 and not header[6] & 3
        assert ((header[2] & 1) << 2 | header[3] >> 6) == 2
        size = (header[3] & 3) << 11 | header[4] << 3 | header[5] >> 5
        assert size > 7 and pos + size <= len(adts)
        units.append((adts[pos + 7:pos + size], 0))
        pos += size
    assert len(units) == count + 1
    return single_track_init((SOURCES / '48000/init.mp4').read_bytes(), 2), units[:count]


def write_lane(path, init, units, scale, duration, per_segment, first_dts, nested, *,
               gop_size=0, composition_bias=0):
    path.parent.mkdir(parents=True)
    prefix = 'chunks/' if nested else ''
    if nested:
        (path.parent / 'chunks').mkdir()
    map_uri = prefix + 'initial.mp4'
    (path.parent / map_uri).write_bytes(init)
    sequence = 203 if gop_size else 18
    lines = ['#EXTM3U', '#EXT-X-VERSION:7', '#EXT-X-PLAYLIST-TYPE:VOD', '#EXT-X-TARGETDURATION:2',
             f'#EXT-X-MEDIA-SEQUENCE:{sequence}', f'#EXT-X-MAP:URI="{map_uri}"']
    chunks = []
    for i, start in enumerate(range(0, len(units), per_segment)):
        chunk = units[start:start + per_segment]
        encoded = fragment(i + 1, first_dts + start * duration, duration, chunk, bool(gop_size),
                           gop_size=gop_size, composition_bias=composition_bias)
        assert len(encoded) <= 256 * 1024
        uri = f'{prefix}part-{i:02}.m4s'
        (path.parent / uri).write_bytes(encoded)
        lines.extend([f'#EXTINF:{len(chunk) * duration / scale:.6f},', uri])
        chunks.append(encoded)
    assert 0 < len(chunks) <= 40
    path.write_text('\n'.join(lines + ['#EXT-X-ENDLIST', '']), encoding='ascii')
    return init + b''.join(chunks)


def fixture(folder, fps, count, nested):
    root = folder / ('local choice A' if nested else 'local-choice-B')
    root.mkdir()
    name = 'selected.alpha.m3u8' if nested else 'selected-beta.m3u8'
    audio_name = 'sessions/audio/main.m3u8' if nested else 'audio/sound.m3u8'
    video_name = 'sessions/video/main.m3u8' if nested else 'video/motion.m3u8'
    master = root / name
    master.write_text('#EXTM3U\n#EXT-X-VERSION:7\n'
                      f'#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="s",NAME="SynthStereo",URI="{audio_name}"\n'
                      '#EXT-X-STREAM-INF:BANDWIDTH=400000,RESOLUTION=640x360,AUDIO="s"\n'
                      f'{video_name}\n', encoding='ascii')
    init, units, gop_size, bias = video_source(count, fps, with_filler=not nested)
    video = write_lane(root / video_name, init, units, fps, 1, 32 if nested else 16, fps, nested,
                       gop_size=gop_size, composition_bias=bias)
    assert count * RATE % (fps * SAMPLES) == 0
    init, units = audio_source(count * RATE // (fps * SAMPLES), 431 if nested else 547, 773 if nested else 827)
    audio = write_lane(root / audio_name, init, units, RATE, SAMPLES, 19 if nested else 23,
                       (fps + bias) * RATE // fps, nested)
    _, pts, yuv = oracle(video, 'video', fps)
    _, _, pcm = oracle(audio, 'audio', RATE)
    ref = list(zip([t * RATE // fps for t in pts], rgba_reference(yuv)))
    expected = array('f', (sample * (0.75 / 32768) for sample in np.frombuffer(pcm, '<i2'))).tobytes()
    assert len(ref) == count and len(expected) == count * RATE // fps * BYTES
    return master, ref, expected


def wait_for(proc, folder, marker):
    deadline = time.monotonic() + 14
    path = folder / 'player.log'
    while time.monotonic() < deadline and proc.poll() is None:
        log = path.read_text(errors='replace')
        if marker in log:
            return
        assert '取得・復号エラー' not in log or marker == '取得・復号エラー', path
        time.sleep(.02)
    raise AssertionError((marker, path))


@contextmanager
def player(args, root, screen):
    with capture(root, RATE, 'paced') as alsa, (root / 'player.log').open('w') as log:
        env = dict(os.environ, DISPLAY=screen, NICONICO_UI_FONT=str(args.font), LIBGL_ALWAYS_SOFTWARE='1',
                   LP_NUM_THREADS='2', ALSA_CONFIG_PATH=str(alsa), LD_PRELOAD=str(args.output / 'backend.so'),
                   NICO_PACED_RATE=str(RATE), NICO_BACKEND_PCM=str(root / 'backend.pcm'),
                   NICO_BACKEND_TIMES=str(root / 'backend.tsv'), XDG_DATA_HOME=str(root / 'data'), XDG_CONFIG_HOME=str(root / 'config'),
                   XDG_CACHE_HOME=str(root / 'cache'))
        if getattr(args, 'ui_trace', False):
            env['NICO_LOCAL_VOD_UI_TRACE'] = str(root / 'ui.log')
            env.pop('NICO_LOCAL_VOD_UI_SOFTWARE_CLOCK', None)
        proc = subprocess.Popen(['stdbuf', '-oL', args.player, '--local-split-vod'], env=env,
                                stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        try:
            window = subprocess.check_output(['xdotool', 'search', '--sync', '--onlyvisible', '--name',
                                              'Niconico Desktop V'], env=env, text=True, timeout=8).splitlines()[0]
            yield proc, env, window
            close_window(screen, window)
            assert proc.wait(timeout=8) == 0
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()


def enter(env, window, path, click):
    for command in (['mousemove', '--window', window, '160', '145', 'click', '1'],
                    ['key', 'ctrl+a'], ['type', '--clearmodifiers', str(path)],
                    ['mousemove', '--window', window, '770', '145', 'click', '1'] if click else ['key', 'Return']):
        subprocess.run(['xdotool', *command], env=env, check=True, timeout=8)


def positive(args, root, screen, master, ref, pcm, click):
    root.mkdir()
    with player(args, root, screen) as (proc, env, window):
        wait_for(proc, root, 'マスタープレイリストを選択')
        enter(env, window, master, click)
        wait_for(proc, root, '再生完了')
        time.sleep(.12)
        resources = process_sample(proc.pid) if getattr(args, 'ui_trace', False) else None
    trace = [line.split() for line in (root / 'player.log').read_text().splitlines() if line.startswith('split ')]
    pictures = [(int(e[2]), e[6]) for e in trace if e[1] == 'picture']
    skipped = [int(e[2]) for e in trace if e[1] == 'skip']
    assert pictures == [row for row in ref if row[0] not in skipped]
    assert len(pictures) + len(skipped) == len(ref)
    if args.require_complete_images:
        assert not skipped, (root, skipped)
    played, = [int(e[2]) for e in trace if e[1] == 'closed']
    assert played == len(pcm) // BYTES
    measured = measure_audio(root, pcm, 0, played, independent=True)
    if resources is None:
        assert measured['interior_zero_periods'] == 0
    assert int(next(e[5] for e in trace if e[1] == 'picture')) < int(next(e[2] for e in trace if e[1] == 'eof'))
    assert measured['virtual_clock'][0][0] < int(next(e[2] for e in trace if e[1] == 'eof'))
    max_pictures, max_pcm = map(int, next(e[2:] for e in trace if e[1] == 'budget'))
    assert 0 < max_pictures <= 12 and 0 < max_pcm <= 230400
    report = dict(case=root.name, pictures=len(pictures), expected_pictures=len(ref),
                  skipped_pts=skipped, pcm_frames=played, pcm_max_lsb=measured['pcm_max_lsb'],
                  max_pictures=max_pictures, max_pcm_frames=max_pcm,
                  interior_silence_periods=measured['interior_zero_periods'],
                  source_sha256=sha256(master.read_bytes()).hexdigest())
    if resources is not None:
        ui = [line.split() for line in (root / 'ui.log').read_text().splitlines()]
        commits = [list(map(int, row[1:])) for row in ui if row[0] == 'commit']
        assert any(row[:2] == ['audio_api', '1'] for row in ui)
        assert [pts for _, pts, _, _, _ in commits] == [pts for pts, _ in pictures]
        # Positive values measure the media clock's progress past the picture's
        # PTS at the canvas draw, corroborated by the next UI draw callback.
        lateness = sorted((cursor - pts) * 1000 / RATE for _, pts, _, cursor, _ in commits)
        pcm_bytes = (root / 'backend.pcm').read_bytes()
        size = PERIOD * BYTES
        first = measured['leading_zero_periods'] * size
        last = len(pcm_bytes) - measured['trailing_zero_periods'] * size
        interior = (pcm_bytes[at:at + size] == bytes(size) for at in range(first, last, size))
        longest_gap = max((sum(1 for _ in run) for silent, run in groupby(interior) if silent), default=0)
        callbacks = rows(root / 'backend.tsv')
        gaps = [(b[0] - a[0]) / 1e6 for a, b in zip(callbacks, callbacks[1:])]
        report.update(committed=len(commits),
                      canvas_pts_late_p95_ms=statistics.quantiles(lateness, n=100, method='inclusive')[94],
                      canvas_pts_late_max_ms=max(lateness),
                      longest_interior_silence_ms=longest_gap * PERIOD * 1000 / RATE,
                      longest_pcm_write_gap_ms=max(gaps),
                      process_cpu_s=resources[1], peak_rss_kib=resources[3])
    print(json.dumps(report), flush=True)


def negatives(args, screen, master):
    for case in ('external', 'traversal', 'protected', 'malformed', 'symlink', 'fifo'):
        root = args.output / case
        root.mkdir()
        local = root / 'source'
        shutil.copytree(master.parent, local)
        choice = local / master.name
        video = local / 'sessions/video/main.m3u8'
        frag = local / 'sessions/video/chunks/part-00.m4s'
        if case in ('external', 'traversal'):
            bad = 'https://example.invalid/file.m3u8' if case == 'external' else '../elsewhere.m3u8'
            choice.write_text(choice.read_text().replace('sessions/video/main.m3u8', bad))
        elif case == 'protected':
            video.write_text(video.read_text().replace('#EXT-X-MAP',
                             '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="key"\n#EXT-X-MAP'))
        elif case == 'malformed':
            frag.write_bytes(frag.read_bytes()[:-1])
        elif case == 'symlink':
            frag.rename(root / 'outside.m4s')
            frag.symlink_to(root / 'outside.m4s')
        else:
            frag.unlink()
            os.mkfifo(frag)
        with player(args, root, screen) as (proc, env, window):
            wait_for(proc, root, 'マスタープレイリストを選択')
            enter(env, window, choice, True)
            wait_for(proc, root, '取得・復号エラー')
        text = (root / 'player.log').read_text()
        assert 'split picture ' not in text and 'split start ' not in text and 'split eof ' not in text, case
        print(f'{case}: rejected by the local UI without presentation', flush=True)


def main():
    parser = ArgumentParser(description=__doc__)
    for name in ('player', 'font', 'output'):
        parser.add_argument('--' + name, type=Path, required=True)
    parser.add_argument('--require-complete-images', action='store_true')
    args = parser.parse_args()
    for name in ('player', 'font', 'output'):
        setattr(args, name, getattr(args, name).resolve())
    args.output.mkdir()
    subprocess.run(['gcc', '-O2', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC',
                    '-o', args.output / 'backend.so', TESTS / 'audio_gap' / 'trace_backend.c',
                    '-ldl'], check=True)
    prepared = []
    for label, fps, count, nested in [('nested-25', 25, 64, True), ('flat-30-filler', 30, 48, False)]:
        folder = args.output / (label + '-fixture')
        folder.mkdir()
        prepared.append((label, nested, *fixture(folder, fps, count, nested)))
    with display(args.output) as screen:
        for label, click, *sample in prepared:
            positive(args, args.output / label, screen, *sample, click)
        negatives(args, screen, prepared[0][2])


if __name__ == '__main__':
    main()
