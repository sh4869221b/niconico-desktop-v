"""Serial Linux GUI/ALSA A/B measurements on the 32-second synthetic fixture."""
import argparse
from array import array
from collections import Counter
import hashlib
import json
import math
import os
from pathlib import Path
from statistics import median
import subprocess
import sys
import time
from types import SimpleNamespace

from fixture import FixtureServer, SEGMENTS
from smoke import (AUDIO_GAP, BLOCK_BYTES, PAGE_FRAMES, PAGE_NS, RATE, compare_blocks,
                   display, player, rows)


PERIOD = 1024


def save(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')


def sha(data):
    return hashlib.sha256(data).hexdigest()


def distribution(values):
    if not values:
        return {}
    ordered = sorted(values)
    return {'count': len(ordered), 'median': median(ordered),
            'p95': ordered[math.ceil(len(ordered) * .95) - 1], 'max': ordered[-1]}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def affinity(text):
    result = set()
    for part in text.split(','):
        ends = part.split('-')
        if len(ends) > 2 or not all(end.isdecimal() for end in ends):
            raise ValueError(f'invalid CPU range {part!r}')
        low, high = int(ends[0]), int(ends[-1])
        if high < low:
            raise ValueError(f'invalid CPU range {part!r}')
        result.update(range(low, high + 1))
    return result


def oracle_pcm(path):
    raw = path.read_bytes()
    require(sys.byteorder == 'little', 'the virtual capture uses little-endian float stereo')
    require(len(raw) == 4 * SEGMENTS * PAGE_FRAMES, 'incomplete stereo s16le oracle')
    source = array('h')
    source.frombytes(raw)
    # The synthetic player starts at 75% volume, and each i16*gain is exact in f32.
    result = array('f', (sample * (0.75 / 32768) for sample in source))
    return result.tobytes()


def pcm_report(folder, expected):
    captured = (folder / 'backend.pcm').read_bytes()
    require(captured == (folder / 'captured.pcm').read_bytes(), 'ALSA capture differs from interposer')
    writes = rows(folder / 'backend.tsv')
    require(bool(writes) and all(want == done == PERIOD for _, _, want, done in writes),
            'short or absent virtual ALSA write')
    require(len(writes) * BLOCK_BYTES == len(captured), 'backend write count differs from capture')
    lead, tail, inserted, pending, missing = compare_blocks(expected, captured, BLOCK_BYTES)
    require(pending == 0 and missing == 0, f'source PCM missing {missing} periods, pending {pending}')
    # compare_blocks verifies every non-padding period against the next oracle bytes and
    # rejects any mismatch or reorder. Group contiguous blanks by the blocked PCM cursor.
    gaps = []
    for backend_index, media_period in inserted:
        if not gaps or gaps[-1]['media_frame'] != media_period * PERIOD:
            gaps.append({'media_frame': media_period * PERIOD, 'first_backend_period': backend_index,
                         'periods': 0, 'segment': media_period * PERIOD // PAGE_FRAMES,
                         'previous_write_end_s': writes[backend_index - 1][1] / 1e9})
        gaps[-1]['periods'] += 1
    deadlines = {}
    for segment in range(1, SEGMENTS):
        media_frame = segment * PAGE_FRAMES
        prior = sum(gap['periods'] for gap in gaps if gap['media_frame'] < media_frame)
        index = lead + media_frame // PERIOD + prior
        deadlines[segment] = writes[index - 1][1]
    return {'oracle_frames_matched': len(expected) // 8, 'missing_frames': 0,
            'leading_silent_periods': lead, 'trailing_silent_periods': tail,
            'inserted_silent_periods': len(inserted), 'inserted_silent_ms': len(inserted) * PERIOD * 1000 / RATE,
            'starvation_episodes': len(gaps), 'gaps': gaps, 'first_need_write_end_ns': deadlines,
            'alsa_write_interval_ms': distribution([(b[0] - a[0]) / 1e6 for a, b in zip(writes, writes[1:])])}


def render_report(events, requests, rss, peak, pcm):
    photos = [(t, *map(int, d)) for t, kind, _, d in events if kind == 'picture']
    ready = [(t, *map(int, d)) for t, kind, _, d in events if kind == 'ready']
    media = [r for r in requests if r.segment is not None]
    require([r.segment for r in media] == list(range(SEGMENTS)), 'nonsequential/missing HTTP segments')
    require([r[1] for r in ready] == list(range(SEGMENTS)), 'nonsequential/missing segment results')
    require([(s, i) for _, s, i, _ in photos] == [(s, i) for s in range(SEGMENTS) for i in range(4)],
            'missing or reordered picture presentation')
    picture_lag_ms = []
    for _, segment, index, position in photos:
        pts = segment * PAGE_NS + index * PAGE_NS // 4
        require(pts <= position < pts + PAGE_NS // 4, 'picture outside PTS interval')
        picture_lag_ms.append((position - pts) / 1e6)
    for request in media[3:]:
        require(request.started >= photos[(request.segment - 3) * 4 + 3][0], 'fetch ahead exceeded three pages')
    segments = []
    for request, (ready_at, segment, pictures, high_pcm) in zip(media, ready):
        require(request.finished is not None and not request.truncated, 'unfinished segment')
        require(pictures <= 12 and high_pcm <= 3 * PAGE_FRAMES, 'decoded queue exceeded capacity')
        # Reader timestamps bound notification delivery. These two metrics include any GUI
        # polling/scheduling latency; decode-only CPU timing comes from the V instrumentation.
        segments.append({'segment': segment, 'get_s': request.started,
                         'http_finished_s': request.finished, 'ready_observed_s': ready_at,
                         'http_ms': (request.finished - request.started) * 1000,
                         'get_to_ready_ms': (ready_at - request.started) * 1000,
                         'http_finish_to_ready_ms': (ready_at - request.finished) * 1000,
                         'first_picture_s': photos[4 * segment][0], 'retained_pictures': pictures,
                         'pcm_high_frames': high_pcm, 'rss_kib': rss.get(segment),
                         'gap_periods': 0})
    for gap in pcm['gaps']:
        timing = segments[gap['segment']]
        timing['gap_periods'] += gap['periods']
        boundary = gap['previous_write_end_s']
        gap['phase_at_previous_write_end'] = (
            'before_get' if boundary < timing['get_s'] else
            'http' if boundary < timing['http_finished_s'] else
            'post_http_before_ready_observed' if boundary < timing['ready_observed_s'] else
            'after_ready_observed')
    stages = [(t, int(d[0]), d[1]) for t, kind, _, d in events if kind == 'stage']
    stalls = [{'position_ns': pos, 'wall_ms': (next_t-t)*1000}
              for (t,pos,name), (next_t,_,_) in zip(stages, stages[1:])
              if name == 'バッファリング' and pos > 0]
    return {'segments': segments, 'ui_stalls': stalls, 'startup_ms': (photos[0][0]-media[0].started)*1000,
            'rss_peak_kib': peak, 'picture_cursor_lag_ms': distribution(picture_lag_ms),
            'max_retained_pictures': max(r[2] for r in ready),
            'max_pcm_frames': max(r[3] for r in ready),
            'segments_missing_pcm_deadline': sum(s['gap_periods'] > 0 for s in segments),
            'get_to_ready_ms': distribution([s['get_to_ready_ms'] for s in segments]),
            'get_to_ready_over_page_time': sum(s['get_to_ready_ms'] > PAGE_NS / 1e6 for s in segments),
            'http_ms': distribution([s['http_ms'] for s in segments]),
            'stages': [{'observed_s': t, 'position_ns': p, 'stage': name} for t,p,name in stages]}

# SHA-256 over each displayed 640x360 RGBA frame. Derived offline from seg0:
# FFmpeg decoded yuv420p, then the fixture's limited-range BT.601 integer transform.
RGBA_HASHES = (
    '59900acb62fa2cfb29a9cfa99003e63220e00d67cfda49ef364ad4808adcad6f',
    '0acd8df2f285562fd9037686b2837d7a02bc563fc3c08325c275159bc7a3bda9',
    '3f7aa8fadbc664f436d575c6b6513bf5dffe7dcaa3866fa39f055d2e61ab9634',
    '6188161700c82d1440214600062ca73dd01152a9a00f2c011c11338ffa583abd',
)


def profile(events, report, pcm):
    segments = report['segments']
    fetch = {}
    decode = {}
    accept = {}
    uploaded = []
    conversions = {}
    ui = []
    decode_keys = ('start_ns', 'end_ns', 'parse_ns', 'avc_ns', 'rgba_ns', 'aac_ns',
                   'cpu_ns', 'heap_bytes', 'free_bytes', 'unmapped_bytes', 'allocated_bytes')
    for _, kind, _, fields in events:
        if kind == 'perf-fetch':
            seg, start, end = map(int, fields)
            if seg >= 0:
                require(seg not in fetch, 'duplicate fetch trace')
                fetch[seg] = (start, end)
        elif kind == 'perf-decode':
            seg, *values = map(int, fields)
            require(seg not in decode and len(values) == len(decode_keys), 'invalid perf-decode')
            decode[seg] = dict(zip(decode_keys, values))
        elif kind == 'perf-accept':
            seg, ready_at = map(int, fields)
            require(seg not in accept, 'duplicate perf-accept trace')
            accept[seg] = ready_at
        elif kind == 'perf-convert':
            seg, index, duration = map(int, fields)
            require((seg, index) not in conversions, 'duplicate UI conversion trace')
            conversions[seg, index] = duration
        elif kind == 'perf-frame':
            seg, index, start, end = map(int, fields[:-1])
            require(0 <= index < 4 and fields[-1] == RGBA_HASHES[index],
                    f'RGBA mismatch at segment {seg}, frame {index}')
            uploaded.append({'segment': seg, 'index': index, 'start_ns': start, 'end_ns': end,
                             'sha256': fields[-1]})
        elif kind == 'perf-ui':
            keys = ('segment', 'now_ns', 'max_interval_ns', 'max_draw_ns', 'total_draw_ns', 'ticks')
            require(len(fields) == len(keys), 'invalid perf-ui')
            ui.append(dict(zip(keys, map(int, fields))))
    indices = list(range(SEGMENTS))
    require(sorted(fetch) == indices and sorted(decode) == indices and sorted(accept) == indices,
            'missing fetch/decode/accept trace; build both players with -d stream_perf')
    require([(f['segment'], f['index']) for f in uploaded] ==
            [(s, i) for s in indices for i in range(4)], 'missing or reordered RGBA upload')
    if conversions:
        require(conversions.keys() == {(f['segment'], f['index']) for f in uploaded},
                'UI conversion trace does not cover all uploads')
        for frame in uploaded:
            frame['conversion_ns'] = conversions[frame['segment'], frame['index']]
    require(bool(ui), 'missing perf-ui trace')
    for i, s in enumerate(segments):
        fstart, fend = fetch[i]
        d = decode[i]
        require(fstart <= fend <= d['start_ns'] <= d['end_ns'] <= accept[i], 'invalid stage ordering')
        s.update(decode=d, fetch_start_ns=fstart, fetch_end_ns=fend, accept_ns=accept[i],
                 fetch_ms=(fend-fstart)/1e6, decode_ms=(d['end_ns']-d['start_ns'])/1e6,
                 worker_to_accept_ms=(accept[i]-d['end_ns'])/1e6,
                 worker_cpu_ms=d['cpu_ns']/1e6,
                 worker_off_cpu_ms=(d['end_ns']-d['start_ns']-d['cpu_ns'])/1e6)
        if i:
            s['allocated_since_prior_decode_bytes'] = d['allocated_bytes']-decode[i-1]['allocated_bytes']
            # Virtual ALSA write finishes immediately before the next callback reads
            # the ring. Positive headroom means the UI saw the result before that read.
            s['accept_headroom_ms'] = (pcm['first_need_write_end_ns'][i] - accept[i]) / 1e6
        for key in ('parse', 'avc', 'rgba', 'aac'):
            s[key + '_ms'] = d[key + '_ns']/1e6
    for gap in pcm['gaps']:
        s = segments[gap['segment']]
        # Same CLOCK_MONOTONIC domain on Linux: classify the first missed callback
        # near its preceding real ALSA write completion, independently of reader timestamps.
        moment = round(gap['previous_write_end_s'] * 1e9)
        gap['phase_at_gap'] = ('before_fetch' if moment < s['fetch_start_ns'] else
                               'fetch' if moment < s['fetch_end_ns'] else
                               'decode' if moment < s['decode']['end_ns'] else
                               'awaiting_ui_accept' if moment < s['accept_ns'] else 'after_accept')
    return {'timings_ms': {key: distribution([s[key] for s in segments]) for key in
                           ('fetch_ms','decode_ms','worker_cpu_ms','worker_off_cpu_ms','parse_ms',
                            'avc_ms','rgba_ms','aac_ms','worker_to_accept_ms')},
            'gc_peak_heap_bytes': max(d['heap_bytes'] for d in decode.values()),
            'gc_allocated_between_first_last_decode': decode[SEGMENTS-1]['allocated_bytes']-decode[0]['allocated_bytes'],
            'ui_windows': ui, 'uploaded': uploaded,
            'upload_ms': distribution([(f['end_ns']-f['start_ns'])/1e6 for f in uploaded]),
            'ui_conversion_ms': distribution([duration/1e6 for duration in conversions.values()]),
            'ui_interval_max_ms_per_window': distribution([w['max_interval_ns']/1e6 for w in ui]),
            'ui_max_draw_ms_per_window': distribution([w['max_draw_ns']/1e6 for w in ui])}


def cgroup_counters():
    path = Path('/sys/fs/cgroup/cpu.stat')
    if not path.is_file():
        return {}
    values = dict(line.split() for line in path.read_text().splitlines())
    return {name: int(values[name]) for name in ('nr_periods', 'nr_throttled', 'throttled_usec')
            if name in values}


def run(args, label, run_number, condition, executable, expected, name):
    folder = args.output / f'{run_number:02d}-{condition}-{label}'
    delays = {args.delay_segment: args.delay_ms / 1000} if condition == 'delay' else {}
    active = SimpleNamespace(player=executable, font=args.font, output=args.output)
    counters_before = cgroup_counters()
    with FixtureServer(args.fixture, delays=delays) as server, player(active, name, folder, server) as app:
        child = app.proc.pid
        actual_cpus = sorted(os.sched_getaffinity(child))
        require(actual_cpus == sorted(os.sched_getaffinity(0)), 'player CPU affinity differs')
        app.wait('stage', lambda _, d: d == [str(SEGMENTS*PAGE_NS), '再生完了'], timeout=120)
        time.sleep(3 * PERIOD / RATE)
        # /proc stat fields 14/15 are process user/kernel ticks, including all renderer threads.
        mem = {}
        for line in Path(f'/proc/{child}/status').read_text().splitlines():
            key, _, value = line.partition(':')
            if key in ('RssAnon', 'RssFile', 'RssShmem'):
                mem[key] = int(value.split()[0])
        counters_after = cgroup_counters()
        fields = Path(f'/proc/{child}/stat').read_text().rsplit(')', 1)[1].split()
        process_cpu_s = (int(fields[11]) + int(fields[12]))/os.sysconf('SC_CLK_TCK')
    events = list(app.events)
    save(folder / 'events.json', events)
    pcm = pcm_report(folder, expected)
    report = render_report(events, server.requests, app.rss_by_segment, app.peak_kib, pcm)
    report['profile'] = profile(events, report, pcm)
    result = dict(label=label, condition=condition, run=run_number, pcm=pcm, render=report,
                  pid=child, process_cpu_s=process_cpu_s, cpus=actual_cpus, final_rss_kib=mem,
                  cgroup_before=counters_before, cgroup_after=counters_after,
                  cgroup_delta={k: counters_after[k]-v for k,v in counters_before.items()
                                if k in counters_after})
    save(folder / 'report.json', result)
    print(f'{folder.name}: gaps {pcm["inserted_silent_periods"]} periods, '
          f'decode p95 {report["profile"]["timings_ms"]["decode_ms"]["p95"]:.1f} ms, '
          f'RSS {report["rss_peak_kib"]} KiB', flush=True)
    return result


def summarize(results):
    groups = {}
    for result in results:
        groups.setdefault((result['condition'], result['label']), []).append(result)
    summary = {}
    for (scenario, label), runs in groups.items():
        segments = [seg for r in runs for seg in r['render']['segments']]
        summary[f'{scenario}/{label}'] = {
            'runs': len(runs), 'segments': len(segments),
            'segments_missing_pcm_deadline': sum(s['gap_periods'] > 0 for s in segments),
            'gap_periods_each_run': [r['pcm']['inserted_silent_periods'] for r in runs],
            'gap_phase_counts': dict(Counter(gap['phase_at_gap'] for r in runs for gap in r['pcm']['gaps'])),
            'rss_hwm_kib': distribution([r['render']['rss_peak_kib'] for r in runs]),
            'max_pictures': max(r['render']['max_retained_pictures'] for r in runs),
            'max_queued_pcm': max(r['render']['max_pcm_frames'] for r in runs),
            'process_cpu_s': distribution([r['process_cpu_s'] for r in runs]),
            'minimum_accept_headroom_ms': min(s['accept_headroom_ms'] for s in segments if s['segment']),
            'get_to_ready_over_page_time': sum(r['render']['get_to_ready_over_page_time'] for r in runs),
            'startup_ms': distribution([r['render']['startup_ms'] for r in runs]),
            'pooled_segment_ms': {key: distribution([s[key] for s in segments])
                                  for key in ('fetch_ms','decode_ms','parse_ms','avc_ms','rgba_ms',
                                              'aac_ms','worker_cpu_ms','worker_off_cpu_ms','worker_to_accept_ms')},
        }
    normal = [r for r in results if r['condition'] == 'normal']
    paired = []
    for i in range(0, len(normal) - 1, 2):
        a, b = sorted(normal[i:i+2], key=lambda r: r['label'])
        require(a['label'] == 'A' and b['label'] == 'B', 'invalid pair ordering')
        decode95 = lambda r: r['render']['profile']['timings_ms']['decode_ms']['p95']
        paired.append({'pair': i//2 + 1, 'order': normal[i]['label']+normal[i+1]['label'],
                       'candidate_minus_baseline_decode_p95_ms': decode95(b) - decode95(a),
                       'candidate_minus_baseline_gap_periods':
                           b['pcm']['inserted_silent_periods']-a['pcm']['inserted_silent_periods']})
    summary['paired_normal_differences'] = paired
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ('baseline', 'fixture', 'oracle', 'font', 'output'):
        parser.add_argument('--'+key, type=Path, required=True)
    parser.add_argument('--candidate', type=Path)
    parser.add_argument('--pairs', type=int, choices=(3,4), default=3)
    parser.add_argument('--diagnostic', action='store_true', help='Run a single baseline without injected delay')
    parser.add_argument('--cpus', help='Optional subset of inherited Linux CPU IDs, e.g. 4,6-7')
    parser.add_argument('--delay-segment', type=int, default=1)
    parser.add_argument('--delay-ms', type=int, default=1000)
    args = parser.parse_args()
    if not args.diagnostic and args.candidate is None:
        parser.error('provide --candidate or select --diagnostic')
    if not 0 <= args.delay_segment < SEGMENTS or not 0 < args.delay_ms < 3000:
        parser.error('delay must target a fixture segment and be shorter than the 3-second HTTP timeout')
    inherited = os.sched_getaffinity(0)
    if args.cpus:
        chosen = affinity(args.cpus)
        require(chosen and chosen <= inherited, 'requested CPUs outside inherited affinity')
        os.sched_setaffinity(0, chosen)
    args.output = args.output.resolve()
    args.font = args.font.resolve()
    args.fixture = args.fixture.resolve()
    require(args.font.is_file(), 'font missing')
    binaries = {'A': args.baseline.resolve()}
    if not args.diagnostic:
        binaries['B'] = args.candidate.resolve()
    for binary in binaries.values():
        require(os.access(binary, os.X_OK), f'player is not executable: {binary}')
    expected = oracle_pcm(args.oracle)
    args.output.mkdir()
    schedule = [('normal', 'A')] if args.diagnostic else [
        ('normal', label) for pair in range(args.pairs) for label in ('AB' if pair % 2 == 0 else 'BA')]
    if not args.diagnostic:
        schedule += [('delay', label) for label in ('BA' if args.pairs % 2 else 'AB')]
    assets = ['clip.m3u8','init.mp4'] + [f'seg{i}.m4s' for i in range(SEGMENTS)]
    meta = {'cpus': sorted(os.sched_getaffinity(0)), 'kernel': os.uname().release,
            'virtual_alsa_rate': RATE, 'llvmpipe_threads': 2, 'schedule': schedule,
            'cgroup_cpu_max': (Path('/sys/fs/cgroup/cpu.max').read_text().strip()
                               if Path('/sys/fs/cgroup/cpu.max').is_file() else None),
            'delay_segment': args.delay_segment, 'delay_ms': args.delay_ms,
            'binaries': {k: {'path': str(p), 'sha256': sha(p.read_bytes())} for k,p in binaries.items()},
            'oracle_s16le_sha256': sha(args.oracle.read_bytes()), 'font_sha256': sha(args.font.read_bytes()),
            'fixture_sha256': {n: sha((args.fixture/n).read_bytes()) for n in assets}}
    save(args.output/'conditions.json', meta)
    subprocess.run(['gcc','-O2','-Wall','-Wextra','-Werror','-shared','-fPIC','-o',
                    args.output/'backend.so', AUDIO_GAP/'trace_backend.c','-ldl'], check=True)
    results = []
    with display(args.output) as name:
        for number, (condition, label) in enumerate(schedule, 1):
            results.append(run(args, label, number, condition, binaries[label], expected, name))
            save(args.output/'summary.json', summarize(results))


if __name__ == '__main__':
    main()
