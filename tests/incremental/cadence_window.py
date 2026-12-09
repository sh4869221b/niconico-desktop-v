"""Run the official UI's loopback player under Linux Xvfb and paced virtual ALSA.

Use --legacy-fixture with the bdb04b7 player to reproduce its three input gates.
Use --fixture with a player built with -d stream_trace -d stream_perf to verify
the short-GOP transport, every uploaded RGBA frame and every virtual PCM write.
The cadence report records skipped frames and added silence even when bit-exact
output is correct; --require-realtime makes those timing misses fail the run.
"""

import argparse
from array import array
from bisect import bisect_right
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time
from unittest.mock import patch

from benchmark import cgroup_counters, distribution, require, sha
import fixture
from smoke import AUDIO_GAP, BLOCK_BYTES, RATE, compare_blocks, display, player, rows

PERIOD = 1024
SECOND_NS = 1_000_000_000
TOTAL_NS = 4_800_000_000
TOTAL_FRAMES = 230400
PICTURES_PER_GOP = 4
PICTURE_QUEUE_CAP = 12
FRAGMENT_CAP = 256 * 1024


def make_old_gate_cases(root, large_fixture):
    initial = (fixture.SOURCE / 'init.mp4').read_bytes()
    old_init = fixture.retime_init(initial)
    for fps in (25, 30):
        source = large_fixture / str(fps)
        require((source / 'seg0.m4s').stat().st_size > FRAGMENT_CAP,
                'old byte-gate fixture must exceed 256 KiB')
        yield (f'{fps}-timescale', source, 'unsupported loopback initialization', False)
        directory = root / f'{fps}-byte-gate-input'
        directory.mkdir()
        (directory / 'init.mp4').write_bytes(old_init)
        for file in ('clip.m3u8', 'seg0.m4s', 'seg1.m4s'):
            shutil.copyfile(source / file, directory / file)
        yield (f'{fps}-bytes', directory, 'decimal field exceeds limit', True)

    directory = root / 'eight-sample-gate-input'
    directory.mkdir()
    (directory / 'init.mp4').write_bytes(old_init)
    shutil.copyfile(large_fixture / '25' / 'clip.m3u8', directory / 'clip.m3u8')
    video = fixture.original_video(initial) * 2
    audio = fixture.continuous_audio()
    for page in range(2):
        data = fixture.fragment(page, video, audio, picture_duration=1)
        require(len(data) < FRAGMENT_CAP, 'eight-sample gate must fit the HTTP body cap')
        first = max(0, page * fixture.AUDIO_UNITS - 1)
        last = (page + 1) * fixture.AUDIO_UNITS
        require(fixture.packet_payloads(old_init + data) == [video, audio[first:last]],
                'independent ffprobe sample extraction differs from eight-AU gate')
        (directory / f'seg{page}.m4s').write_bytes(data)
    yield ('eight-samples', directory, 'unexpected loopback sample count', True)


def old_gates(args, name):
    results = []
    for case, source, expected, media_requested in make_old_gate_cases(args.output, args.legacy_fixture):
        with fixture.FixtureServer(source) as server, player(args, name, args.output / case, server) as app:
            _, _, fields = app.wait('error')
            paths = [request.path for request in server.requests]
            expected_paths = ['/clip.m3u8', '/init.mp4']
            if media_requested:
                expected_paths.append('/seg0.m4s')
            reason = ' '.join(fields)
            require(reason == expected and paths == expected_paths, f'{case}: {reason} {paths}')
            require(all(kind not in ('ready', 'picture') for _, kind, _, _ in app.events),
                    f'{case}: app accepted media before rejection')
        results.append({'case': case, 'error': reason, 'requests': paths,
                        'first_fragment_bytes': (source / 'seg0.m4s').stat().st_size})
    return results


def pcm_oracle(source):
    require(sys.byteorder == 'little', 'the virtual ALSA capture uses little-endian stereo')
    exact = (source / 'expected.pcm').read_bytes()
    independent = (source / 'ffmpeg.s16le').read_bytes()
    require(len(exact) == len(independent) == TOTAL_FRAMES * 4, 'incomplete stereo s16le oracles')
    expected, ffmpeg = array('h'), array('h')
    expected.frombytes(exact)
    ffmpeg.frombytes(independent)
    difference = max(abs(a - b) for a, b in zip(expected, ffmpeg))
    require(difference <= 1, f'continuous pure V oracle differs from FFmpeg by {difference} s16 LSB')
    # The initial player gain is exactly representable as float32 for each i16 sample.
    return array('f', (sample * (0.75 / 32768) for sample in expected)).tobytes(), difference


def pcm_report(folder, source, page_frames):
    expected, ffmpeg_delta = pcm_oracle(source)
    observed = (folder / 'backend.pcm').read_bytes()
    require(observed == (folder / 'captured.pcm').read_bytes(),
            'virtual ALSA PCM differs from the write interposer')
    writes = rows(folder / 'backend.tsv')
    require(bool(writes) and all(wanted == actual == PERIOD for _, _, wanted, actual in writes),
            'short or absent ALSA writes')
    require(len(writes) * BLOCK_BYTES == len(observed), 'ALSA trace period count differs from PCM')
    lead, tail, inserted, pending, missing = compare_blocks(expected, observed, BLOCK_BYTES)
    gap_indices = {backend for backend, _ in inserted}
    # The write start and the matched PCM's first frame give a virtual sink clock.
    # Its position freezes in inserted silent periods and has no hardware latency.
    cursor = 0
    positions = []
    for index, (start, _, _, _) in enumerate(writes):
        advances = lead <= index < len(writes) - tail - pending and index not in gap_indices
        positions.append((start, cursor, advances))
        if advances:
            cursor += PERIOD
    require(cursor == (TOTAL_FRAMES - missing * PERIOD), 'virtual sink cursor accounting mismatch')

    gaps = []
    for backend, consumed_periods in inserted:
        frame = consumed_periods * PERIOD
        if not gaps or gaps[-1]['media_frame'] != frame:
            gaps.append({'media_frame': frame, 'first_backend_period': backend, 'periods': 0,
                         'blocking_page': (frame + PERIOD - 1) // page_frames,
                         'previous_write_end_ns': writes[backend - 1][1]})
        gaps[-1]['periods'] += 1
    return {
        'matched_source_frames': cursor,
        'missing_source_frames': missing * PERIOD,
        'max_continuous_oracle_delta_from_ffmpeg_s16_lsb': ffmpeg_delta,
        'leading_silent_periods': lead,
        'trailing_silent_periods': tail,
        'inserted_silent_periods': len(inserted),
        'inserted_silence_ms': len(inserted) * PERIOD * 1000 / RATE,
        'unresolved_silent_periods': pending,
        'gaps': gaps,
        'write_interval_ms': distribution([(b[0] - a[0]) / 1e6 for a, b in zip(writes, writes[1:])]),
    }, positions


def parse_entries(events, kind):
    return [fields for _, event, _, fields in events if event == kind]


def indexed_trace(events, kind, keys, pages):
    output = {}
    for fields in parse_entries(events, kind):
        seg, *values = map(int, fields)
        require(seg not in output and len(values) == len(keys), f'invalid {kind}: {fields}')
        output[seg] = dict(zip(keys, values))
    require(sorted(output) == list(range(pages)), f'missing {kind}; build with -d stream_perf')
    return output


def segment_report(events, requests, ready, pcm, pages, fps, delayed_segment):
    fetch = indexed_trace(events, 'perf-fetch', ('start', 'end'), pages)
    decode = indexed_trace(events, 'perf-decode',
                           ('start', 'end', 'parse', 'avc', 'rgba', 'aac', 'cpu',
                            'heap', 'free', 'unmapped', 'allocated'), pages)
    accept = indexed_trace(events, 'perf-accept', ('at',), pages)
    by_page = []
    page_ns = SECOND_NS * PICTURES_PER_GOP // fps
    for request, (segment, picture_count, pcm_frames) in zip(requests, ready):
        d = decode[segment]
        f = fetch[segment]
        a = accept[segment]['at']
        require(request.finished is not None and f['start'] <= f['end'] <= d['start'] <= d['end'] <= a,
                f'invalid timing at page {segment}')
        by_page.append({
            'page': segment, 'wall_get_s': request.started, 'wall_response_s': request.finished,
            'fetch_start_ns': f['start'], 'fetch_end_ns': f['end'], 'decode_end_ns': d['end'],
            'accept_ns': a, 'fetch_ms': (f['end'] - f['start']) / 1e6,
            'decode_ms': (d['end'] - d['start']) / 1e6,
            'parse_ms': d['parse'] / 1e6, 'avc_ms': d['avc'] / 1e6, 'aac_ms': d['aac'] / 1e6,
            'worker_rgba_ms': d['rgba'] / 1e6, 'worker_cpu_ms': d['cpu'] / 1e6,
            'worker_to_accept_ms': (a - d['end']) / 1e6, 'get_to_accept_ms': (a - f['start']) / 1e6,
            'queued_pictures': picture_count, 'pcm_frames': pcm_frames,
        })
    for gap in pcm['gaps']:
        require(gap['blocking_page'] < pages, 'virtual sink gap outside media')
        segment = by_page[gap['blocking_page']]
        at = gap['previous_write_end_ns']
        gap['phase'] = (
            'before_fetch' if at < segment['fetch_start_ns'] else
            ('injected_delay_fetch' if segment['page'] == delayed_segment else 'fetch')
            if at < segment['fetch_end_ns'] else
            'decode' if at < segment['decode_end_ns'] else
            'awaiting_ui_accept' if at < segment['accept_ns'] else
            'after_accept'
        )

    return {
        'per_page': by_page,
        'timings_ms': {key: distribution([page[key] for page in by_page]) for key in
                       ('fetch_ms', 'decode_ms', 'parse_ms', 'avc_ms', 'aac_ms', 'worker_rgba_ms',
                        'worker_cpu_ms', 'worker_to_accept_ms', 'get_to_accept_ms')},
        'gc_peak_heap_bytes': max(d['heap'] for d in decode.values()),
        'pages_over_nominal_get_to_accept': sum(page['get_to_accept_ms'] > page_ns / 1e6 for page in by_page),
    }


def picture_report(events, oracle, fps, sink):
    picture_total = len(oracle)
    pictures = [list(map(int, fields)) for fields in parse_entries(events, 'picture')]
    uploads = parse_entries(events, 'perf-frame')
    conversions = parse_entries(events, 'perf-convert')
    cadence = parse_entries(events, 'perf-cadence')
    require(bool(pictures) and len(pictures) == len(uploads) == len(conversions),
            'missing picture, conversion, or upload traces')
    require(not cadence or len(cadence) == len(pictures), 'missing exact presentation traces')
    times = [start for start, _, _ in sink]
    period_ns = PERIOD * SECOND_NS // RATE
    pcm_first_ns = next((start for start, _, advances in sink if advances), None)
    require(pcm_first_ns is not None, 'no virtual sink playback clock')

    frames = []
    last_frame = -1
    for event, ((page, index, cursor), upload, conversion) in enumerate(zip(pictures, uploads, conversions)):
        require(len(upload) in (5, 6), f'invalid perf-frame schema: {upload}')
        segment, slot, start, end = map(int, upload[:4])
        digest = upload[4]
        require((page, index) == (segment, slot) and (page, index) == tuple(map(int, conversion[:2])),
                'presentation/upload/conversion traces disagree')
        frame = page * PICTURES_PER_GOP + index
        require(0 <= index < PICTURES_PER_GOP and last_frame < frame < picture_total,
                f'picture presentation is out of order at frame {frame}')
        last_frame = frame
        pts = frame * SECOND_NS // fps
        following = (frame + 1) * SECOND_NS // fps
        if cadence:
            require(list(map(int, cadence[event])) == [page, index, pts, cursor, start],
                    f'applied presentation timestamp/cursor differs at frame {frame}')
        if len(upload) == 6:
            require(int(upload[5]) == pts, f'applied presentation PTS differs at frame {frame}')
        # A depleted queue can freeze precisely at a GOP boundary with the
        # next GOP unavailable. Its old tail can still be uploaded late.
        boundary_hold = index == PICTURES_PER_GOP - 1 and cursor == following
        require(pts <= cursor < following or boundary_hold,
                f'presentation outside the exact PTS interval at frame {frame}')
        require(digest == oracle[frame] and start <= end, f'oracle pixel mismatch at frame {frame}')

        sink_index = bisect_right(times, start) - 1
        sink_position_ns = 0
        if sink_index >= 0:
            write_start, sink_frame, advances = sink[sink_index]
            sink_position_ns = sink_frame * SECOND_NS // RATE
            if advances:
                sink_position_ns += min(period_ns, start - write_start)
        frames.append({
            'frame': frame, 'page': page, 'index': index, 'pts_ns': pts, 'cursor_ns': cursor,
            'upload_start_ns': start, 'upload_end_ns': end, 'rgba_sha256': digest,
            'conversion_ns': int(conversion[2]), 'cursor_lag_ms': (cursor - pts) / 1e6,
            'cursor_deadline_missed': boundary_hold,
            'virtual_sink_minus_video_pts_ms': (sink_position_ns - pts) / 1e6,
            'upload_after_first_pcm_ms': (start - pcm_first_ns) / 1e6,
        })

    skipped = sorted(set(range(picture_total)) - {frame['frame'] for frame in frames})
    deadlines = [frame['frame'] for frame in frames
                 if frame['virtual_sink_minus_video_pts_ms'] >= 1000 / fps]
    ui_keys = ('page', 'now_ns', 'max_interval_ns', 'max_draw_ns', 'total_draw_ns', 'ticks')
    ui_windows = [dict(zip(ui_keys, map(int, data))) for data in parse_entries(events, 'perf-ui')]
    require(ui_windows, 'missing render-loop timings')
    sink_skews = [frame['virtual_sink_minus_video_pts_ms'] for frame in frames]
    return {
        'frames': frames, 'frames_expected': picture_total, 'frames_uploaded': len(frames),
        'direct_named_pts_trace': bool(cadence or len(uploads[0]) == 6),
        'skipped_frames': skipped,
        'uploads_after_cursor_deadline': [frame['frame'] for frame in frames if frame['cursor_deadline_missed']],
        'uploads_late_by_at_least_one_frame_at_virtual_sink': deadlines,
        'picture_cursor_lag_ms': distribution([frame['cursor_lag_ms'] for frame in frames]),
        'virtual_sink_minus_video_pts_ms': {'min': min(sink_skews), **distribution(sink_skews)},
        'actual_upload_interval_ms': distribution([(b['upload_start_ns'] - a['upload_start_ns']) / 1e6
                                                   for a, b in zip(frames, frames[1:])]),
        'ui_conversion_ms': distribution([frame['conversion_ns'] / 1e6 for frame in frames]),
        'gl_upload_ms': distribution([(frame['upload_end_ns'] - frame['upload_start_ns']) / 1e6
                                      for frame in frames]),
        'ui_max_interval_ms_per_window': distribution([ui['max_interval_ns'] / 1e6 for ui in ui_windows]),
        'ui_max_draw_ms_per_window': distribution([ui['max_draw_ns'] / 1e6 for ui in ui_windows]),
        'ui_windows': ui_windows,
    }


def run_cadence(args, name, fps):
    pages = fps * 6 // 5
    page_frames = RATE * PICTURES_PER_GOP // fps
    source = args.fixture / str(fps)
    oracle = (source / 'rgba.sha256').read_text().splitlines()
    require(len(oracle) == pages * PICTURES_PER_GOP, f'{fps}: missing independent RGBA oracle')
    delay = {args.delay_segment: args.delay_seconds} if args.delay_segment is not None else {}
    folder = args.output / str(fps)
    launch = time.monotonic()
    with fixture.FixtureServer(source, segment_count=pages, delays=delay) as server, \
            player(args, name, folder, server) as app:
        first, generation, _ = app.wait('picture', timeout=15)
        require(not any(r.segment == pages - 1 for r in server.requests), 'final media requested at startup')
        ended, _, _ = app.wait('stage', lambda g, d: g == generation and d == [str(TOTAL_NS), '再生完了'],
                              timeout=45)
        time.sleep(3 * PERIOD / RATE)
        peak_rss = app.peak_kib
        # Read the player alone, including its decode threads, before closing the window.
        stat = Path(f'/proc/{app.proc.pid}/stat').read_text().rsplit(')', 1)[1].split()
        cpu_ticks = int(stat[11]) + int(stat[12])  # utime + stime, after fields 1 and 2.
        process_cpu_ms = cpu_ticks * 1000 / os.sysconf('SC_CLK_TCK')

    events = app.events
    require(all(g == generation for _, kind, g, _ in events if not kind.startswith('deadline-')),
            'simple cadence run contains unexpected playback generations')
    require(not parse_entries(events, 'error'), 'unexpected player error')
    requests = [r for r in server.requests if r.segment is not None]
    require([r.segment for r in requests] == list(range(pages)), 'missing or nonsequential media requests')
    require(all(r.sent_bytes == (source / f'seg{r.segment}.m4s').stat().st_size <= FRAGMENT_CAP and not r.truncated
                for r in requests), 'partial or oversized successful HTTP body')
    ready = [list(map(int, fields)) for fields in parse_entries(events, 'ready')]
    require([item[0] for item in ready] == list(range(pages)), 'missing or nonsequential ready notifications')
    pictures_high = max(item[1] for item in ready)
    pcm_high = max(item[2] for item in ready)
    require(0 < pictures_high <= PICTURE_QUEUE_CAP and 0 < pcm_high <= page_frames * 3,
            f'decoded queue exceeded budget: {pictures_high} pictures, {pcm_high} PCM frames')

    pcm, sink_clock = pcm_report(folder, source, page_frames)
    video = picture_report(events, oracle, fps, sink_clock)
    segments = segment_report(events, requests, ready, pcm, pages, fps, args.delay_segment)
    stages = [(stamp, int(data[0]), data[1]) for stamp, kind, _, data in events if kind == 'stage']
    stalls = [{'media_position_ns': pos, 'wall_ms': (after - before) * 1000}
              for (before, pos, stage), (after, _, _) in zip(stages, stages[1:])
              if stage == 'バッファリング' and pos > 0]
    metrics = {
        'fps': fps, 'mode': 'serial' if args.serial else 'parallel', 'media_duration_s': TOTAL_NS / SECOND_NS,
        'delay': delay, 'startup_from_launch_ms': (first - launch) * 1000,
        'startup_from_first_get_ms': (first - requests[0].started) * 1000,
        'first_picture_to_completion_ms': (ended - first) * 1000,
        'first_picture_to_last_get_ms': (requests[-1].started - first) * 1000,
        'first_picture_to_last_response_ms': (requests[-1].finished - first) * 1000,
        'player_cpu_ms': process_cpu_ms,
        'rss_high_water_kib': peak_rss, 'max_queued_pictures': pictures_high,
        'max_staged_pcm_frames': pcm_high, 'max_fragment_http_body_bytes': max(r.sent_bytes for r in requests),
        'ui_stalls': stalls, 'pcm': pcm, 'video': video, 'segments': segments,
    }
    (folder / 'metrics.json').write_text(json.dumps(metrics, indent=2) + '\n')
    require(not pcm['missing_source_frames'] and not pcm['unresolved_silent_periods'],
            f'{fps}: incomplete PCM; see {folder / "metrics.json"}')
    return metrics


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('player', 'font', 'output'):
        parser.add_argument('--' + name, type=Path, required=True)
    sources = parser.add_mutually_exclusive_group(required=True)
    sources.add_argument('--fixture', type=Path, help='short-cadence fixture root with 25 and 30 directories')
    sources.add_argument('--legacy-fixture', type=Path, help='legacy large fixture root from cadence.py')
    parser.add_argument('--rate', type=int, choices=(25, 30), action='append')
    parser.add_argument('--serial', action='store_true', help='force serial workers in the same profiled player')
    parser.add_argument('--delay-segment', type=int)
    parser.add_argument('--delay-seconds', type=float, default=.5)
    parser.add_argument('--require-realtime', action='store_true')
    args = parser.parse_args()
    for name in ('player', 'font', 'output', 'fixture', 'legacy_fixture'):
        path = getattr(args, name)
        if path is not None:
            setattr(args, name, path.resolve())
    if not os.access(args.player, os.X_OK) or not args.font.is_file():
        parser.error('the player must be executable and the font must exist')
    rates = args.rate or (25, 30)
    if len(rates) != len(set(rates)):
        parser.error('each rate may only be specified once')
    if args.delay_segment is not None and not (0 < args.delay_segment < min(rates) * 6 // 5
                                               and 0 < args.delay_seconds < 3):
        parser.error('choose an interior delay segment and a delay below the HTTP timeout of 3 seconds')

    args.output.mkdir()
    subprocess.run(['gcc', '-O2', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC', '-o',
                    args.output / 'backend.so', AUDIO_GAP / 'trace_backend.c', '-ldl'], check=True)
    before = cgroup_counters()
    with display(args.output) as name, patch.dict(os.environ, {'NICO_STREAM_COMPARE_SERIAL':
                                                               '1' if args.serial else '0'}):
        if args.legacy_fixture is not None:
            results = old_gates(args, name)
        else:
            results = [run_cadence(args, name, fps) for fps in rates]
    manifest = {
        'player_sha256': sha(args.player.read_bytes()),
        'cpu_affinity': sorted(os.sched_getaffinity(0)), 'cgroup_before': before,
        'cgroup_after': cgroup_counters(), 'runs': results,
    }
    (args.output / 'metrics.json').write_text(json.dumps(manifest, indent=2) + '\n')
    if args.legacy_fixture is not None:
        print(json.dumps(results, ensure_ascii=False), flush=True)
    else:
        for run in results:
            print(f'{run["fps"]} fps {run["mode"]}: '
                  f'{run["video"]["frames_uploaded"]}/{run["video"]["frames_expected"]} exact RGBA uploads, '
                  f'{len(run["video"]["uploads_after_cursor_deadline"])} past cursor deadline, '
                  f'{len(run["video"]["uploads_late_by_at_least_one_frame_at_virtual_sink"])} late at virtual sink, '
                  f'{run["pcm"]["matched_source_frames"]} exact PCM frames, '
                  f'{run["pcm"]["inserted_silence_ms"]:.1f} ms inserted silence, '
                  f'{run["rss_high_water_kib"] / 1024:.1f} MiB RSS', flush=True)
        if args.require_realtime:
            require(all(not run['video']['skipped_frames']
                        and not run['video']['uploads_after_cursor_deadline']
                        and not run['video']['uploads_late_by_at_least_one_frame_at_virtual_sink']
                        and not run['pcm']['inserted_silent_periods'] and not run['ui_stalls']
                        for run in results), f'real-time deadlines missed; see {args.output / "metrics.json"}')


if __name__ == '__main__':
    main()
