"""Hosted Windows D3D11/MF long-playback control and transport probe.

An audio-track flag, accepted loopback requests, and native volume readbacks
do not measure decoded PCM, sound continuity, or output at a physical device.
"""

from argparse import ArgumentParser
from collections import Counter
import json
import os
from pathlib import Path
import re
import subprocess
from time import monotonic, sleep
from types import SimpleNamespace

from long_audio_media import load_hls
from windows_mf_gui import Probe, region_colors
from windows_mf_volume import levels
from windows_presentation import Desktop
from windows_watch_gui import VIDEO_ID, upstream
from windows_watch_stream_gui import wait_for_child_close


def audio_segments(files):
    master = files['master.m3u8'].decode('ascii')
    audio = re.search(r'^#EXT-X-MEDIA:TYPE=AUDIO,.*\bURI="([^"]+)"', master, re.MULTILINE)
    assert audio, 'Expected an independent audio rendition'
    playlist = audio[1]
    segments = []
    duration = end = 0.0
    for line in files[playlist].decode('ascii').splitlines():
        if line.startswith('#EXTINF:'):
            duration = float(line[8:].split(',')[0])
        elif line and not line.startswith('#'):
            assert line in files and duration > 0, (line, duration)
            end += duration
            segments.append((end, line))
            duration = 0.0
    assert 179.9 <= end <= 180.1 and len(segments) >= 90, (end, len(segments))
    assert len({name for _, name in segments}) == len(segments)
    return playlist, segments


def clock(probe, *, paused, after=0, minimum=0.0, maximum=179.0):
    rows = probe.rows('mf-clock')
    if len(rows) <= after:
        return None
    pos, duration, ready, stopped, seeking, ended, comment_ms = rows[-1]
    at = float(pos)
    if (ready, stopped, seeking, ended) == ('1', str(int(paused)), '0', '0'):
        if minimum <= at <= maximum:
            assert 179.9 <= float(duration) <= 180.1, rows[-1]
            assert abs(at * 1000 - int(comment_ms)) < 1.1, rows[-1]
            return at
    return None


def stable_playback(probe, seconds):
    """Sample a steady region, excluding initial buffering, seeks, and opens."""
    start = probe.until(lambda: clock(probe, paused=False, minimum=.55))
    began = last_progress = monotonic()
    first_clock_count = len(probe.rows('mf-clock'))
    first_frame_count = len(probe.rows('mf-frame'))
    last_at = start
    max_no_progress = 0.0

    # Bound the test independently of the MF/app clock.
    while True:
        now = monotonic()
        at = clock(probe, paused=False)
        assert at is not None and at >= last_at, (last_at, at)
        assert probe.process.poll() is None
        max_no_progress = max(max_no_progress, now - last_progress)
        assert now - last_progress < 3.0, ('steady clock stopped', last_at, at)
        if at > last_at:
            last_progress = now
        last_at = at
        if now - began >= seconds and at - start >= seconds:
            break
        assert now - began < seconds + 5, ('steady interval ran too slowly', at - start, now - began)
        sleep(.20)

    elapsed = now - began
    assert abs(at - start - elapsed) <= 3.0, (at - start, elapsed)
    all_clocks = probe.rows('mf-clock')[first_clock_count:]
    assert len(all_clocks) >= int(seconds * 5), len(all_clocks)
    assert all(row[2:6] == ['1', '0', '0', '0'] for row in all_clocks), 'Non-steady MF clock state'
    frames = probe.rows('mf-frame')[first_frame_count:]
    assert len(frames) >= int(seconds * 10), len(frames)
    assert all(row[2] == '1' for row in frames), 'MF lost the audio track'
    pts = [int(row[0]) for row in frames]
    # Native OnVideoStreamTick timestamps are in 100 ns units.
    gaps = [(right - left) / 10_000_000 for left, right in zip(pts, pts[1:])]
    assert 0 < min(gaps) and max(gaps) <= 1.0, (min(gaps), max(gaps))
    assert pts[-1] - pts[0] >= (seconds - 1.0) * 10_000_000, (pts[0], pts[-1])
    return dict(start=start, end=at, wall_seconds=round(elapsed, 3),
                frames=len(frames), max_video_pts_gap=round(max(gaps), 4),
                max_clock_observation_gap=round(max_no_progress, 3))


def expect_native(probe, path, wanted):
    count = 2 * len(wanted)
    probe.until(lambda: len(levels(path)) >= count or None)
    rows = levels(path)
    assert len(rows) == count, rows
    for pair, volume in zip(zip(rows[::2], rows[1::2]), wanted):
        assert [phase for phase, _ in pair] == ['source', 'ready'], pair
        assert all(abs(actual - volume) < .006 for _, actual in pair), (pair, volume)
    return rows


def wait_audio(probe, requests, since, playlist, segments, target):
    expected = next(name for end, name in segments if end >= target)
    probe.until(lambda: playlist in requests[since:] and expected in requests[since:] or None)
    return expected


def exercise(app, font, work, port, requests, pairs, audio):
    playlist, segments = audio
    catalog_trace, player_trace = work / 'catalog.trace', work / 'player.trace'
    native_trace, output_trace = work / 'native-volume.trace', work / 'catalog.log'
    temp = work / 'temp'
    temp.mkdir()
    env = dict(os.environ, NICONICO_UI_FONT=str(font), NICO_WATCH_UI_TRACE=str(catalog_trace),
               NICONICO_FIXTURE_LIBRARY_DIR=str(work), NICO_GUI_WATCH_TRACE=str(player_trace),
               NICO_MF_VOLUME_TRACE=str(native_trace), TEMP=str(temp), TMP=str(temp))
    for key in ('USERPROFILE', 'APPDATA', 'LOCALAPPDATA', 'XDG_CACHE_HOME', 'HOME'):
        env[key] = str(temp)
    for key in ('NICO_CATALOG_TEST_ACCOUNT', 'NICO_WATCH_SYNTHETIC_SESSION'):
        env.pop(key, None)
    desktop = Desktop()
    with output_trace.open('wb') as output:
        process = subprocess.Popen([app, '--watch-ui-fixture', str(port), '--gui-stream'],
                                   env=env, cwd=work, stdout=output, stderr=subprocess.STDOUT)
    catalog, player = Probe(catalog_trace, process), Probe(player_trace, process)
    catalog_hwnd = None
    try:
        catalog_hwnd = catalog.until(lambda: desktop.window(process))
        desktop.user.SetForegroundWindow(catalog_hwnd)
        controls = catalog.until(lambda: next(iter(catalog.rows('catalog-controls')), None))
        qx, qy, sx, sy = map(int, controls[:4])
        desktop.click(catalog_hwnd, qx, qy)
        for char in 'synthetic':
            desktop.post(catalog_hwnd, 0x0102, ord(char), 1)
        desktop.click(catalog_hwnd, sx, sy)
        card = catalog.until(lambda: next((row for row in catalog.rows('catalog-card')
                                           if row[0] == VIDEO_ID), None))
        thumbnail = tuple(map(int, card[1:3]))

        def launch(index):
            desktop.user.SetForegroundWindow(catalog_hwnd)
            desktop.click(catalog_hwnd, *thumbnail)
            child_row = catalog.until(lambda: rows[index - 1] if
                                      len(rows := catalog.rows('gui-child')) >= index else None)
            child = SimpleNamespace(pid=int(child_row[0]))
            hwnd = catalog.until(lambda: desktop.window(child))
            assert child.pid != process.pid and hwnd != catalog_hwnd
            desktop.user.SetForegroundWindow(hwnd)
            return child, hwnd

        child, hwnd = launch(1)
        controls = player.until(lambda: next(iter(player.rows('service-gui-controls')), None))
        px, py, qx, qy, rx, ry, rw, ix, iy = map(int, controls[:9])
        cx, cy = map(int, controls[11:13])
        player.until(lambda: clock(player, paused=False, minimum=.55))
        first_native = expect_native(player, native_trace, [.75])
        colors = player.until(lambda: count if (count := region_colors(desktop, hwnd, ix, iy)) >= 5 else None)
        steady = stable_playback(player, 60)
        assert playlist in requests
        audio_hits = Counter(requests)
        # Final complete segments correspond to the elapsed media clock; do
        # not credit unique prefetches later in the playlist as coverage.
        needed = [name for end, name in segments if end <= steady['end'] - 2]
        assert len(needed) >= 29 and all(audio_hits[name] for name in needed), [
            name for name in needed if not audio_hits[name]]
        print(json.dumps(dict(steady, desktop_colors=colors, audio_segments_covered=len(needed),
                              audio_segment_requests=sum(audio_hits[name] for _, name in segments),
                              native_startup=first_native)), flush=True)

        desktop.click(hwnd, px, py)
        pause = player.until(lambda: clock(player, paused=True, minimum=60))
        pause_frames = len(player.rows('mf-frame'))
        sleep(1.5)
        paused_at = clock(player, paused=True, minimum=60)
        assert paused_at is not None and abs(paused_at - pause) <= .08, (paused_at, pause)
        assert len(player.rows('mf-frame')) <= pause_frames + 2

        seek_anchor = len(requests)
        old_clock = len(player.rows('mf-clock'))
        desktop.click(hwnd, rx + int(rw * .60), ry)
        seek = player.until(lambda: clock(player, paused=True, after=old_clock,
                                          minimum=105, maximum=111))
        desktop.click(hwnd, px, py)
        after_seek = stable_playback(player, 5)
        assert seek - .5 <= after_seek['start'] <= seek + 1.5, (seek, after_seek)
        # A seek within the same source can reuse prefetched media. Require
        # every overlapping AU segment in this generation, and separately
        # count which segments were already requested before the seek.
        seek_audio = [name for (start, _), (end, name) in zip([(0, '')] + segments, segments)
                      if end > seek and start < after_seek['end']]
        assert len(seek_audio) >= 3 and all(name in requests for name in seek_audio), seek_audio
        prefetched = sum(name in requests[:seek_anchor] for name in seek_audio)
        refetched = sum(name in requests[seek_anchor:] for name in seek_audio)
        print(json.dumps(dict(seek=seek, after_seek=after_seek, seek_segments=seek_audio,
                              requested_before_seek=prefetched, requested_after_seek=refetched)), flush=True)
        desktop.click(hwnd, px, py)
        before_quality = player.until(lambda: clock(player, paused=True, minimum=after_seek['end']))
        vx, vy, vw, mx, my = map(int, player.rows('mf-audio-controls')[-1])
        desktop.click(hwnd, vx + int(vw * .62), vy)
        volume = player.until(lambda: float(rows[-1][0]) if (rows := player.rows('mf-volume')) else None)
        assert .45 <= volume <= .75, volume
        desktop.click(hwnd, mx, my)
        player.until(lambda: player.rows('mf-mute') == [['1', '0.00']] or None)

        def switch_quality(count, was_at, expected_volumes):
            prior_clocks = len(player.rows('mf-clock'))
            prior_requests = len(requests)
            desktop.click(hwnd, qx, qy)
            player.until(lambda: len(player.rows('service-open')) == count or None)
            restored_at = player.until(lambda: clock(player, paused=True, after=prior_clocks,
                                                       minimum=was_at - .35, maximum=was_at + .35))
            assert desktop.window(child) == hwnd and len(catalog.rows('gui-child')) == 1
            native = expect_native(player, native_trace, expected_volumes)
            return restored_at, prior_requests, native

        restored, muted_anchor, muted_native = switch_quality(2, before_quality, [.75, 0.0])
        desktop.click(hwnd, px, py)
        muted = stable_playback(player, 5)
        assert muted['start'] >= restored - .5 and muted['start'] <= restored + 1.5
        muted_audio = wait_audio(player, requests, muted_anchor, playlist, segments, restored + 3)

        desktop.click(hwnd, mx, my)
        player.until(lambda: player.rows('mf-mute') == [['1', '0.00'],
                                                        ['0', f'{volume:.2f}']] or None)
        unmuted = stable_playback(player, 5)
        desktop.click(hwnd, px, py)
        resume = player.until(lambda: clock(player, paused=True, minimum=unmuted['end']))
        restored, unmuted_anchor, unmuted_native = switch_quality(3, resume, [.75, 0.0, volume])
        desktop.click(hwnd, px, py)
        quality_play = stable_playback(player, 5)
        assert quality_play['start'] >= restored - .5 and quality_play['start'] <= restored + 1.5
        unmuted_audio = wait_audio(player, requests, unmuted_anchor, playlist, segments, restored + 3)
        assert not player.rows('service-watch-failure')
        assert pairs == [[['v-low', 'a'], ['v-high', 'a']], [['v-low', 'a']],
                         [['v-high', 'a']]], pairs

        print(json.dumps(dict(pause=pause, seek=seek, after_seek=after_seek,
                              resumed_seek_audio_segments=seek_audio,
                              quality_muted=muted, quality_unmuted=quality_play,
                              muted_audio_segment=muted_audio, unmuted_audio_segment=unmuted_audio,
                              native_muted=muted_native, native_unmuted=unmuted_native)), flush=True)

        desktop.click(hwnd, cx, cy)
        wait_for_child_close(catalog, 1, 3)
        assert desktop.window(process) == catalog_hwnd and desktop.window(child) is None
        player_trace.rename(work / 'first-player.trace')
        native_trace.rename(work / 'first-volume.trace')
        reopen_requests = len(requests)
        second, second_hwnd = launch(2)
        assert second.pid != child.pid
        player.until(lambda: clock(player, paused=False, minimum=.55, maximum=4.0))
        reopen_native = expect_native(player, native_trace, [.75])
        reopened = stable_playback(player, 5)
        assert reopened['start'] < 4
        reopen_audio = wait_audio(player, requests, reopen_requests, playlist, segments, 3)
        assert not player.rows('service-watch-failure')
        desktop.post(second_hwnd, 0x0010)
        wait_for_child_close(catalog, 2, 4)
        assert desktop.window(process) == catalog_hwnd and desktop.window(second) is None
        assert requests.count('guest') == 4 and requests.count('search') == 1
        assert all(route not in requests for route in ('account', 'signed-watch', 'wrong-watch-route'))
        assert pairs[-1] == [['v-high', 'a']] and len(pairs) == 4, pairs
        print(json.dumps(dict(reopened=reopened, native_reopen=reopen_native,
                              reopened_audio_segment=reopen_audio, child_exits=2,
                              sound_or_pcm='not measured by this probe')), flush=True)
    except (AssertionError, OSError, ValueError, TypeError):
        for trace in (output_trace, catalog_trace, player_trace):
            if trace.exists():
                tail = trace.read_text(encoding='utf-8', errors='replace')[-3500:]
                print(tail.encode('ascii', 'backslashreplace').decode('ascii'), flush=True)
        print(f'Fixture request counts: {Counter(requests)}, grants: {pairs}', flush=True)
        raise
    finally:
        if catalog_hwnd and process.poll() is None:
            desktop.post(catalog_hwnd, 0x0010)
        try:
            exit_code = process.wait(timeout=8)
            assert exit_code == 0, ('catalog exit code', exit_code)
            print('Catalog exit code 0', flush=True)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=6)
            raise


def main():
    parser = ArgumentParser(description=__doc__)
    for name in ('app', 'font', 'folder', 'work'):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    files = load_hls(args.folder.resolve(strict=True))
    audio = audio_segments(files)
    work = args.work.resolve()
    work.mkdir()
    with upstream(files, catalog=True) as (port, requests, pairs):
        exercise(args.app.resolve(strict=True), args.font.resolve(strict=True), work, port,
                 requests, pairs, audio)


if __name__ == '__main__':
    main()
