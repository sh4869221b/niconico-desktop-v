"""Drive the Windows vlang/gui installed-FFmpeg selector and playback."""

from argparse import ArgumentParser
from contextlib import contextmanager
import json
import os
from pathlib import Path
import subprocess
import time
from types import SimpleNamespace

from windows_mf_gui import Probe, region_colors
from windows_presentation import Desktop
from windows_watch_gui import VIDEO_ID, upstream

SECONDS = 22


def media(ffmpeg, root):
    for name, generator, codec in (
        ('video', f'testsrc2=size=640x360:rate=25:duration={SECONDS}',
         ['-c:v', 'libx264', '-threads', '1', '-g', '50', '-bf', '0', '-sc_threshold', '0']),
        ('audio', f'sine=frequency=440:sample_rate=48000:duration={SECONDS}',
         ['-c:a', 'aac', '-ac', '2']),
    ):
        suffix = 'cmfv' if name == 'video' else 'cmfa'
        subprocess.run([ffmpeg, '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', generator,
                        *codec, '-f', 'hls', '-hls_playlist_type', 'vod', '-hls_time', '2',
                        '-hls_segment_type', 'fmp4', '-hls_fmp4_init_filename', f'{name}.mp4',
                        '-hls_segment_filename', f'{name}%02d.{suffix}', f'{name}.m3u8'],
                       cwd=root, check=True, timeout=30)
    (root / 'master.m3u8').write_text(
        '#EXTM3U\n#EXT-X-VERSION:7\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Synthetic",DEFAULT=YES,'
        'AUTOSELECT=YES,URI="audio.m3u8"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1000000,RESOLUTION=640x360,'
        'CODECS="avc1.64001e,mp4a.40.2",AUDIO="audio"\nvideo.m3u8\n', encoding='ascii')
    return {p.name: p.read_bytes() for p in root.iterdir()}


@contextmanager
def windows(args, desk, port, phase):
    work = args.work / phase
    work.mkdir()
    env = dict(os.environ, NICONICO_UI_FONT=str(args.font), NICONICO_FIXTURE_LIBRARY_DIR=str(args.work),
               NICO_WATCH_UI_TRACE=str(work / 'catalog.trace'),
               NICO_GUI_WATCH_TRACE=str(work / 'player.trace'))
    with (work / 'app.log').open('wb') as log:
        process = subprocess.Popen([args.app, '--watch-ui-fixture', str(port), '--gui-stream'],
                                   env=env, stdout=log, stderr=subprocess.STDOUT)
    catalog = Probe(work / 'catalog.trace', process)
    child = Probe(work / 'player.trace', process)
    hwnd = None
    try:
        hwnd = catalog.until(lambda: desk.window(process))
        desk.user.SetForegroundWindow(hwnd)
        yield hwnd, catalog, child
    except Exception:
        for file in work.iterdir():
            print(file.name, file.read_text(encoding='utf-8', errors='replace')[-5000:], flush=True)
        raise
    finally:
        if hwnd and process.poll() is None:
            desk.post(hwnd, 0x0010)
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=6)
            raise


def control(probe, section, name):
    return probe.until(lambda: next((tuple(map(int, row[1:3]))
                                    for row in reversed(probe.rows(section)) if row[0] == name), None))


def config(desk, hwnd, catalog, engine, path=''):
    desk.click(hwnd, *control(catalog, 'catalog-shell-control', 'catalog-settings'))
    if engine == 'ffmpeg':
        desk.click(hwnd, *control(catalog, 'catalog-shell-control', 'catalog-ffmpeg-path'))
        for ch in path:
            desk.post(hwnd, 0x0102, ord(ch), 1)
    name = 'catalog-backend-mf' if engine == 'media-foundation' else 'catalog-backend-ffmpeg'
    desk.click(hwnd, *control(catalog, 'catalog-shell-control', name))
    catalog.until(lambda: [engine] in catalog.rows('catalog-playback-saved') or None)


def launch(desk, hwnd, catalog, child):
    search = catalog.until(lambda: next(iter(catalog.rows('catalog-controls')), None))
    qx, qy, sx, sy = map(int, search[:4])
    desk.click(hwnd, qx, qy)
    for ch in 'synthetic':
        desk.post(hwnd, 0x0102, ord(ch), 1)
    desk.click(hwnd, sx, sy)
    card = catalog.until(lambda: next((row for row in catalog.rows('catalog-card') if row[0] == VIDEO_ID), None))
    desk.click(hwnd, *map(int, card[1:3]))
    pid = int(catalog.until(lambda: next(iter(catalog.rows('gui-child')), None))[0])
    child_hwnd = child.until(lambda: desk.window(SimpleNamespace(pid=pid)))
    desk.user.SetForegroundWindow(child_hwnd)
    controls = child.until(lambda: next(iter(child.rows('service-gui-controls')), None))
    return child_hwnd, pid, list(map(int, controls))


def clock(probe, test, engine='ffmpeg'):
    states = probe.rows(engine + '-clock')
    if states and len(states[-1]) == 7:
        position, duration, ready, paused, seeking, ended, _ = states[-1]
        if test(float(position), int(ready), int(paused), int(seeking), int(ended)):
            return float(position)
    return None


def audio_error(probe):
    for row in reversed(probe.rows('mf-state')):
        label = ' '.join(row)
        if label.startswith('FFmpeg の実音声デバイスを開けません'):
            return label
    return None


def child_tools(pid):
    command = "$r=Get-CimInstance Win32_Process -Filter 'ParentProcessId = %d'; $r | %% Name" % pid
    result = subprocess.run(['pwsh', '-NoProfile', '-NonInteractive', '-Command', command],
                            capture_output=True, check=True, text=True, timeout=8)
    return result.stdout.lower().splitlines()


def main():
    parser = ArgumentParser(description=__doc__)
    for field in ('app', 'font', 'ffmpeg', 'work'):
        parser.add_argument(field, type=Path)
    args = parser.parse_args()
    args.work.mkdir()
    root = args.work / 'media'
    root.mkdir()
    files = media(args.ffmpeg, root)
    prefs = args.work / 'niconico-desktop-v-fixture' / 'playback.json'
    desk = Desktop()
    with upstream(files, catalog=True) as (port, requests, pairs):
        with windows(args, desk, port, 'save') as (hwnd, catalog, _):
            config(desk, hwnd, catalog, 'ffmpeg', str(args.ffmpeg))
            assert json.loads(prefs.read_text(encoding='utf-8'))['ffmpeg']
        audio_failure = None
        with windows(args, desk, port, 'play') as (hwnd, catalog, player):
            window, pid, controls = launch(desk, hwnd, catalog, player)
            px, py, qx, qy, rx, ry, rw, ix, iy, _, _, cx, cy, *_ = controls
            player.until(lambda: ['ffmpeg', 'software', 'waveout'] in player.rows('service-backend') or None)
            start = player.until(lambda: (
                audio_error(player) or clock(player, lambda at, ready, pause, seek, end:
                                             at > 8 and ready and not pause and not seek)), limit=35)
            if isinstance(start, str):
                audio_failure = start
                print(f'Hosted audio blocked: {audio_failure}', flush=True)
            else:
                assert region_colors(desk, window, ix, iy) >= 5
                assert any(entry == 'audio.m3u8' for entry in requests)
                assert 'ffmpeg.exe' in child_tools(pid)
                desk.click(window, px, py)
                paused = player.until(lambda: clock(player, lambda at, ready, pause, seek, end: pause and not seek))
                time.sleep(.25)
                assert abs(clock(player, lambda *_: True) - paused) < .15
                before_seek = len(player.rows('ffmpeg-frame'))
                desk.click(window, rx + int(.55 * rw), ry)
                target = SECONDS * .55
                seeked = player.until(lambda: clock(player, lambda at, ready, pause, seek, end:
                                                    ready and pause and not seek and abs(at - target) < .65),
                                      limit=22)
                player.until(lambda: True if len(player.rows('ffmpeg-frame')) > before_seek else None)
                time.sleep(.25)
                assert len(player.rows('ffmpeg-frame')) == before_seek + 1
                before_quality = len(player.rows('ffmpeg-frame'))
                desk.click(window, qx, qy)
                player.until(lambda: True if len(player.rows('service-open')) >= 2 else None)
                player.until(lambda: clock(player, lambda at, ready, pause, seek, end:
                                           ready and pause and not seek and abs(at - seeked) < .65), limit=22)
                after_quality = player.until(lambda: player.rows('ffmpeg-frame')[before_quality:] or None)
                assert after_quality and all(int(row[0]) / 10_000_000 >= seeked - .08 for row in after_quality)
                desk.click(window, px, py)
                player.until(lambda: clock(player, lambda at, ready, pause, seek, end:
                                           ready and not pause and not seek and at > seeked + .4))
                presented = player.rows('ffmpeg-frame')
                assert len(presented) > 30
                aligned = [abs(int(pts) / 10_000_000 - float(at)) for pts, at, *_ in presented]
                assert sum(delta <= .25 for delta in aligned) >= .9 * len(aligned)
                ended = player.until(lambda: clock(player, lambda at, ready, pause, seek, end: end), limit=25)
                assert ended > 21.5
            desk.click(window, cx, cy)
            catalog.until(lambda: True if catalog.rows('gui-child-closed') else None)
            assert not ({'ffmpeg.exe', 'ffprobe.exe'} & set(child_tools(pid)))
            if audio_failure is None:
                print(f'FFmpeg real output clock passed 8 s, paused seek {seeked:.3f}, EOS {ended:.3f}; child tools closed')
            desk.user.SetForegroundWindow(hwnd)
            config(desk, hwnd, catalog, 'media-foundation')
            assert not json.loads(prefs.read_text(encoding='utf-8'))['ffmpeg']
        with windows(args, desk, port, 'mf') as (hwnd, catalog, player):
            window, _, controls = launch(desk, hwnd, catalog, player)
            player.until(lambda: clock(player, lambda at, ready, pause, seek, end: at >= .5 and ready,
                                       engine='mf'), limit=18)
            assert ['media-foundation'] in player.rows('service-backend')
            desk.click(window, *controls[11:13])
            print('Media Foundation re-selection persisted after restart')
        if audio_failure is not None:
            raise AssertionError(audio_failure)


if __name__ == '__main__':
    main()
