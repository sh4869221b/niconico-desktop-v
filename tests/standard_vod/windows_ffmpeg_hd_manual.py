"""Drive a local synthetic HD fixture through the normal GUI with manual controls."""

from argparse import ArgumentParser
from fractions import Fraction
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import time

from ffmpeg_gui_media import SECONDS, media

MODES = {'720p': (1280, 720), '1080p': (1920, 1080)}
RATE = 30
TRACE_LIMIT = 4 * 1024 * 1024


def verify_source(ffmpeg, root, size):
    probe = ffmpeg.with_name('ffprobe' + ffmpeg.suffix)
    result = subprocess.run(
        [probe, '-v', 'error', '-count_frames', '-show_entries',
         'stream=codec_type,codec_name,width,height,nb_read_frames,sample_rate:format=duration',
         '-of', 'json', root / 'master.m3u8'],
        check=True, capture_output=True, text=True, timeout=60,
    )
    decoded = json.loads(result.stdout)
    video = next(s for s in decoded['streams'] if s['codec_type'] == 'video')
    audio = next(s for s in decoded['streams'] if s['codec_type'] == 'audio')
    if ((video['width'], video['height']) != size or video['codec_name'] != 'h264'
            or int(video['nb_read_frames']) != RATE * SECONDS or audio['codec_name'] != 'aac'
            or audio['sample_rate'] != '48000' or abs(float(decoded['format']['duration']) - SECONDS) > .1):
        raise ValueError('Local fixture did not match the declared HD source.')
    return int(video['nb_read_frames'])


def player_trace(path):
    if not path.exists():
        return []
    with path.open('rb') as trace:
        data = trace.read(TRACE_LIMIT + 1)
    if len(data) > TRACE_LIMIT:
        raise ValueError('Diagnostic trace exceeds its bound.')
    # The player may be appending the last line when the sampler reads it.
    return [line.split() for line in data.decode('utf-8', errors='replace').split('\n')[:-1]]


def report(rows, frame_total, wall):
    clocks = [line for line in rows if line[:1] == ['ffmpeg-clock'] and len(line) == 8]
    frames = [line for line in rows if line[:1] == ['ffmpeg-frame'] and len(line) == 5]
    opens = sum(line[:1] == ['service-open'] for line in rows)
    if opens != 1 or any(line[4:6] != ['0', '0'] for line in clocks if line[3] == '1'):
        raise ValueError('Measure one uninterrupted playback with no pause, seek or quality change.')
    pts = [Fraction(int(line[1]), 10_000_000) for line in frames]
    compatible = all(abs(pts_value - Fraction(round(pts_value * RATE), RATE)) <= Fraction(1, 1000)
                     for pts_value in pts)
    ordered = all(left < right for left, right in zip(pts, pts[1:]))
    device = any(line[3] == '1' for line in frames)
    final = clocks[-1] if clocks else None
    clock_end = float(final[1]) if final else 0.0
    eos = final is not None and final[6] == '1'
    duration = float(final[2]) if final else 0.0
    first_pts = float(pts[0]) if pts else -1.0
    last_pts = float(pts[-1]) if pts else -1.0
    print(f'input_frames={frame_total} texture_uploads={len(frames)} ordered={ordered} '
          f'input_rate_aligned_pts={compatible} device_clock_seen={device} '
          f'first_upload_pts_s={first_pts:.3f} last_upload_pts_s={last_pts:.3f} '
          f'waveout_position_s={clock_end:.3f} duration_s={duration:.3f} eos={eos}', flush=True)
    if wall is not None:
        print(f'first_upload_to_observed_eos_s={wall:.3f}', flush=True)
    if not (0 < len(frames) <= frame_total and ordered and compatible and device and eos
            and 0 <= first_pts <= .1 and last_pts >= SECONDS - .1
            and abs(clock_end - SECONDS) < .2 and abs(duration - SECONDS) < .2):
        raise ValueError('The GUI trace did not establish video and WaveOut progress to EOS.')


def run(args):
    # This module provides the existing synthetic watch/catalog HTTP handlers.
    # Its desktop helpers are not called by this manual launcher.
    from windows_watch_gui import upstream

    args.work.mkdir()
    root = args.work / 'media'
    root.mkdir()
    size = MODES[args.resolution]
    files = media(args.ffmpeg, root, *size, RATE)
    frame_total = verify_source(args.ffmpeg, root, size)
    content = sha256()
    for name, data in sorted(files.items()):
        content.update(name.encode('ascii') + b'\0' + sha256(data).digest())
    print(f'synthetic_source={args.resolution}/{RATE} fixture_inventory_sha256={content.hexdigest()}',
          flush=True)

    trace = args.work / 'player.trace'
    env = dict(os.environ)
    for name in ('LOCALAPPDATA', 'APPDATA', 'USERPROFILE', 'XDG_CACHE_HOME'):
        directory = args.work / name.lower()
        directory.mkdir()
        env[name] = str(directory)
    for name in ('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NICO_WATCH_SYNTHETIC_SESSION', 'FFREPORT'):
        env.pop(name, None)
    env.update(NICONICO_UI_FONT=str(args.font), NICONICO_FIXTURE_LIBRARY_DIR=str(args.work),
               NICO_WATCH_UI_TRACE=str(args.work / 'catalog.trace'), NICO_GUI_WATCH_TRACE=str(trace),
               NO_PROXY='127.0.0.1,localhost')
    print('In Settings, select the provided FFmpeg path. Search for synthetic and open the first result. '
          'After playback completes, close the player and then the catalog.', flush=True)
    print(f'FFmpeg path to enter: {args.ffmpeg}', flush=True)
    first = ended = None
    with upstream(files, catalog=True) as (port, _, _), (args.work / 'app.log').open('wb') as log:
        process = subprocess.Popen([args.app, '--watch-ui-fixture', str(port), '--gui-stream'],
                                   cwd=args.work, env=env, stdout=log, stderr=subprocess.STDOUT)
        deadline = time.monotonic() + 180
        try:
            while process.poll() is None and time.monotonic() < deadline:
                if first is None or ended is None:
                    rows = player_trace(trace)
                    now = time.monotonic()
                    if first is None and any(row[:1] == ['ffmpeg-frame'] for row in rows):
                        first = now
                    if ended is None and any(row[:1] == ['ffmpeg-clock'] and len(row) == 8
                                             and row[6] == '1' for row in rows):
                        ended = now
                        print('GUI EOS observed. Close the player and catalog.', flush=True)
                time.sleep(.1)
            if process.poll() is None:
                raise ValueError('The fixture window reached its three-minute limit.')
            if process.returncode:
                raise ValueError(f'The catalog exited with status {process.returncode}.')
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=5)
    report(player_trace(trace), frame_total, ended - first if first is not None and ended is not None else None)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('resolution', choices=MODES)
    for field in ('app', 'font', 'ffmpeg', 'work'):
        parser.add_argument(field, type=lambda value: Path(value).resolve())
    args = parser.parse_args()
    if os.name != 'nt':
        parser.exit(2, 'Run the manual GUI check on Windows x64.\n')
    try:
        run(args)
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        parser.exit(1, f'{exc}\n')


if __name__ == '__main__':
    main()
