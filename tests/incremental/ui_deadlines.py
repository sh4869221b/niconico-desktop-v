"""Compare the profiled loopback player through its real Xvfb and virtual ALSA entry.

Baseline A uses scalar RGBA conversion. Candidate B uses the normal converter.
The timed callback wraps the official UI frame callback, after gg pacing.
Draw submission and texture upload times do not measure display scanout.
"""

import argparse
from bisect import bisect_left
from contextlib import contextmanager
import json
import os
from pathlib import Path
import subprocess
from types import SimpleNamespace
from unittest.mock import patch

import cadence_window as cadence
from benchmark import distribution, require, sha
from smoke import AUDIO_GAP, display, player

CPUS = {0, 1, 2, 3}
CGROUP = Path('/sys/fs/cgroup')
CONDITIONS = ('normal', 'hold', 'http', 'quiet')
TICK_KEYS = ('tick', 'outer_start', 'outer_end', 'app_start', 'app_end', 'cpu_start', 'cpu_end',
             'poll_start', 'accept_start', 'accept_end', 'poll_end', 'cursor_ns', 'page', 'chosen',
             'uploaded', 'convert_start', 'upload_start', 'upload_end', 'hash_end', 'draw_start',
             'draw_end', 'hold_start', 'hold_end')
UNITS_PER_MS = 1_000_000


def save(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n')


def kernel_counters():
    path = CGROUP / 'cpu.stat'
    if not path.is_file():
        return {}
    keys = ('usage_usec', 'user_usec', 'system_usec', 'nr_periods', 'nr_throttled', 'throttled_usec')
    return {key: int(value) for key, value in
            (line.split() for line in path.read_text().splitlines()) if key in keys}


def schedule(rates, pairs, conditions):
    for pair in range(1, pairs + 1):
        ordered_rates = rates if pair % 2 else rates[::-1]
        ordered_conditions = conditions if pair % 2 else conditions[::-1]
        for condition in ordered_conditions:
            order = 'AB' if (pair % 2 == 1) == (condition == 'normal') else 'BA'
            for fps in ordered_rates:
                for variant in order:
                    yield dict(pair=pair, condition=condition, fps=fps, variant=variant, order=order)


def fixture_manifest(root, rates):
    observed = {}
    for fps in rates:
        folder = root / str(fps)
        pages = fps * 6 // 5
        files = ['clip.m3u8', 'init.mp4', 'rgba.sha256', 'expected.pcm', 'ffmpeg.s16le']
        files += [f'seg{page}.m4s' for page in range(pages)]
        require(all((folder / file).is_file() for file in files), f'{folder}: incomplete fixture')
        require(all((folder / f'seg{page}.m4s').stat().st_size <= cadence.FRAGMENT_CAP
                    for page in range(pages)), f'{folder}: fragment above transport limit')
        oracle = (folder / 'rgba.sha256').read_text().splitlines()
        require(len(oracle) == pages * cadence.PICTURES_PER_GOP and
                all(len(digest) == 64 and all(c in '0123456789abcdef' for c in digest)
                    for digest in oracle), f'{folder}: invalid RGBA oracle')
        cadence.pcm_oracle(folder)
        observed[str(fps)] = {file: sha((folder / file).read_bytes()) for file in files}
    return observed


def timestamp_span(tick, start, end):
    first, last = tick[start], tick[end]
    if first and last:
        require(first <= last, f'{start} after {end} in callback {tick["tick"]}')
        return (last - first) / UNITS_PER_MS
    return None


def callback_report(events, metrics, trial, trace):
    variant = 'baseline' if trial['variant'] == 'A' else 'candidate'
    control = trial['condition'] if trial['condition'] in ('hold', 'quiet') else 'normal'
    config = cadence.parse_entries(events, 'deadline-config')
    require(config == [[variant, control, 'traced' if trace else 'off']],
            f'expected exactly one validated player configuration, observed {config}')
    rows = cadence.parse_entries(events, 'deadline-tick')
    done = cadence.parse_entries(events, 'deadline-done')
    if not trace:
        require(not rows, 'trace-off diagnostics unexpectedly emitted callback records')
        return {
            'config': config[0],
            'timings_ms': {'callback_interval': {}},
            'legacy_per_window_ui_max_interval_ms': metrics['video']['ui_max_interval_ms_per_window'],
        }

    require(rows and all(len(row) == len(TICK_KEYS) for row in rows), 'invalid callback rows')
    count, dropped = map(int, done[0]) if len(done) == 1 and len(done[0]) == 2 else (-1, -1)
    require(count == len(rows) and dropped == 0, f'callback trace incomplete: {done}')
    ticks = [dict(zip(TICK_KEYS, map(int, row))) for row in rows]
    require(all(b['tick'] == a['tick'] + 1 and b['outer_start'] >= a['outer_end']
                for a, b in zip(ticks, ticks[1:])), 'nonsequential or overlapping callbacks')

    video = metrics['video']
    uploads = [tick for tick in ticks if tick['uploaded'] >= 0]
    actual_frames = [frame['frame'] for frame in video['frames']]
    require([tick['uploaded'] for tick in uploads] == actual_frames,
            'callback upload identities disagree with exact PTS/RGBA trace')
    for tick, frame in zip(uploads, video['frames']):
        require(tick['chosen'] == tick['uploaded'] and tick['cursor_ns'] == frame['cursor_ns'],
                f'callback selected/cursor disagrees with upload at frame {frame["frame"]}')
        require((tick['upload_start'], tick['upload_end']) ==
                (frame['upload_start_ns'], frame['upload_end_ns']),
                f'callback upload interval disagrees at frame {frame["frame"]}')
        if control != 'quiet':
            require(tick['draw_start'] >= tick['upload_end'] and tick['draw_end'] >= tick['draw_start'],
                    f'frame {frame["frame"]} was uploaded without an image draw submission')
    holds = [tick for tick in ticks if tick['hold_start']]
    if control == 'hold':
        require(len(holds) == 1 and timestamp_span(holds[0], 'hold_start', 'hold_end') >= 55,
                'controlled ~65 ms UI hold did not occur')
    else:
        require(not holds, 'unexpected UI hold')
    if control == 'quiet':
        require(all(not tick['draw_start'] and not tick['draw_end'] for tick in ticks),
                'quiet diagnostic submitted image draws')

    first_media = next((tick['tick'] for tick in ticks if tick['page'] >= 0), None)
    eof = next((tick['tick'] for tick in ticks if tick['cursor_ns'] >= cadence.TOTAL_NS), None)
    require(first_media is not None and eof is not None and first_media < eof,
            'callback trace does not cover media admission through EOF')
    active = [tick for tick in ticks if first_media <= tick['tick'] <= eof]
    spans = {
        'outer_callback': ('outer_start', 'outer_end'), 'app_draw': ('app_start', 'app_end'),
        'thread_cpu': ('cpu_start', 'cpu_end'), 'poll': ('poll_start', 'poll_end'),
        'accept': ('accept_start', 'accept_end'), 'yuv_to_rgba': ('convert_start', 'upload_start'),
        'texture_transfer': ('upload_start', 'upload_end'), 'hash_trace': ('upload_end', 'hash_end'),
        'image_draw_submission': ('draw_start', 'draw_end'), 'controlled_hold': ('hold_start', 'hold_end'),
    }
    samples = {stage: [span for tick in active
                       if (span := timestamp_span(tick, start, end)) is not None]
               for stage, (start, end) in spans.items()}
    samples['callback_interval'] = [(b['outer_start'] - a['outer_start']) / UNITS_PER_MS
                                    for a, b in zip(active, active[1:])]
    samples['between_callbacks'] = [(b['outer_start'] - a['outer_end']) / UNITS_PER_MS
                                    for a, b in zip(active, active[1:])]
    samples['outer_outside_app'] = [
        outer - app for tick in active if
        (outer := timestamp_span(tick, *spans['outer_callback'])) is not None and
        (app := timestamp_span(tick, *spans['app_draw'])) is not None
    ]
    samples['worker_ready_to_ui_accept'] = [page['worker_to_accept_ms']
                                           for page in metrics['segments']['per_page']]
    # Around a missing slot use the first callback that observes its target PTS.
    # This is the app cursor at callback time, not a display refresh/scanout clock.
    cursor_ticks = [(i, tick['cursor_ns']) for i, tick in enumerate(ticks) if tick['poll_end']]
    cursors = [cursor for _, cursor in cursor_ticks]
    require(cursors and all(a <= b for a, b in zip(cursors, cursors[1:])),
            'playback cursor regressed in a straight-line trial')
    deadline_frames = sorted(set(video['skipped_frames'] + video['uploads_after_cursor_deadline'] +
                                 video['uploads_late_by_at_least_one_frame_at_virtual_sink']))
    window = []
    for frame in deadline_frames:
        pts_ns = frame * cadence.SECOND_NS // trial['fps']
        crossed = bisect_left(cursors, pts_ns)
        index = cursor_ticks[min(crossed, len(cursor_ticks) - 1)][0]
        start = max(0, index - 2)
        neighbors = [{**tick, 'previous_callback_interval_ms':
                      (tick['outer_start'] - ticks[i - 1]['outer_start']) / UNITS_PER_MS if i else None}
                     for i, tick in enumerate(ticks[start:index + 3], start)]
        window.append(dict(frame=frame, pts_ns=pts_ns, callbacks=neighbors,
                           segment=metrics['segments']['per_page'][frame // cadence.PICTURES_PER_GOP]))
    longest_gaps = sorted(
        ({'before': a, 'after': b, 'interval_ms': (b['outer_start'] - a['outer_start']) / UNITS_PER_MS}
         for a, b in zip(active, active[1:])), key=lambda row: row['interval_ms'], reverse=True)[:8]
    return {
        'config': config[0], 'records': count, 'dropped_records': dropped, 'active_callbacks': len(active),
        'first_media_callback': first_media, 'eof_callback': eof,
        'callbacks_with_image_draw': sum(bool(tick['draw_start']) for tick in active),
        'timings_ms': {key: distribution(values) for key, values in samples.items()},
        'hold_callbacks': holds, 'longest_gaps': longest_gaps, 'deadline_windows': window,
    }


def run_trial(args, trial, ordinal, *, test_environment=None, test_preload=()):
    name = '{:02d}-{}-{}fps-{}-{}'.format(
        ordinal, trial['condition'], trial['fps'], trial['order'], trial['variant'])
    root = args.output / name
    root.mkdir()
    control = trial['condition'] if trial['condition'] in ('hold', 'quiet') else 'normal'
    environment = {
        'NICO_UI_DEADLINE_BASELINE': '1' if trial['variant'] == 'A' else '0',
        'NICO_UI_DEADLINE_CONTROL': control,
        'NICO_UI_DEADLINE_TRACE': '0' if args.trace_off else '1',
        'NICO_STREAM_COMPARE_SERIAL': '0',
    }
    if test_environment:
        environment.update(test_environment)
    save(root / 'conditions.json', {**trial, 'environment': environment})

    events = []
    process = {}

    @contextmanager
    def observed_player(options, display_name, folder, server):
        # The ALSA interposer is shared across cases. Other data and Xvfb are private.
        runtime = SimpleNamespace(player=options.player, font=options.font, output=args.output,
                                  test_preload=test_preload)
        process['cgroup_before'] = kernel_counters()
        with player(runtime, display_name, folder, server) as app:
            process['cpu_affinity'] = sorted(os.sched_getaffinity(app.proc.pid))
            require(set(process['cpu_affinity']) == CPUS, 'unexpected player CPU affinity')
            yield app
            status = Path(f'/proc/{app.proc.pid}/status').read_text().splitlines()
            rss = dict(line.split(':', 1) for line in status if line.startswith(
                ('VmHWM:', 'VmRSS:', 'RssAnon:', 'RssFile:', 'RssShmem:')))
            process['final_proc_status_kib'] = {key: int(value.split()[0]) for key, value in rss.items()}
            process['cgroup_after'] = kernel_counters()
        events.extend(app.events)

    options = SimpleNamespace(player=args.player, font=args.font, output=root,
                              fixture=args.fixture, serial=False,
                              delay_segment=9 if trial['condition'] == 'http' else None,
                              delay_seconds=.55)
    with display(root) as display_name, patch.dict(os.environ, environment), \
            patch.object(cadence, 'player', observed_player):
        metrics = cadence.run_cadence(options, display_name, trial['fps'])

    folder = root / str(trial['fps'])
    save(folder / 'events.json', events)
    process['cgroup_delta'] = {key: process['cgroup_after'][key] - value
                              for key, value in process['cgroup_before'].items()
                              if key in process['cgroup_after']}
    metrics['rss_high_water_kib'] = max(metrics['rss_high_water_kib'],
                                       process['final_proc_status_kib']['VmHWM'])
    require(any(kind == 'stage' and fields[1] == '再生中' for _, kind, _, fields in events),
            f'{folder}: the actual GUI did not report playback')
    require(metrics['pcm']['matched_source_frames'] == cadence.TOTAL_FRAMES,
            f'{folder}: virtual audio did not deliver all source PCM')
    require(metrics['video']['direct_named_pts_trace'], f'{folder}: missing exact applied PTS')
    metrics['ui_callbacks'] = callback_report(events, metrics, trial, not args.trace_off)
    metrics.update(trial, process=process, raw_directory=str(folder.relative_to(args.output)))
    save(folder / 'deadline_metrics.json', metrics)
    return metrics


def trial_summary(run):
    video = run['video']
    pcm = run['pcm']
    ui = run['ui_callbacks']
    av = video['virtual_sink_minus_video_pts_ms']
    summary = {
        'frames_uploaded': video['frames_uploaded'],
        'missing_video_frames': len(video['skipped_frames']),
        'missed_cursor_deadlines': len(video['uploads_after_cursor_deadline']),
        'late_by_one_frame_at_virtual_sink': len(video['uploads_late_by_at_least_one_frame_at_virtual_sink']),
        'matched_pcm_frames': pcm['matched_source_frames'],
        'inserted_silence_ms': pcm['inserted_silence_ms'],
        'av_median_ms': av['median'],
        'av_p95_ms': av['p95'],
        'startup_ms': run['startup_from_launch_ms'],
        'player_cpu_ms': run['player_cpu_ms'],
        'player_rss_kib': run['rss_high_water_kib'],
        'max_video_queue': run['max_queued_pictures'],
        'max_staged_pcm_frames': run['max_staged_pcm_frames'],
        'legacy_ui_interval_max_ms': video['ui_max_interval_ms_per_window']['max'],
    }
    for stage, timing in ui['timings_ms'].items():
        if timing:
            summary.update({f'ui_{stage}_{key}_ms': timing[key] for key in ('median', 'p95', 'max')})
    for stage in ('fetch_ms', 'avc_ms', 'aac_ms', 'decode_ms'):
        summary[f'{stage.removesuffix("_ms")}_p95_ms'] = run['segments']['timings_ms'][stage]['p95']
    return summary


def paired_summary(results):
    pending = {}
    pairs = []
    for result in results:
        key = result['pair'], result['condition'], result['fps']
        pending.setdefault(key, {})[result['variant']] = result
        if len(pending[key]) != 2:
            continue
        ab = pending.pop(key)
        summary = {variant: trial_summary(run) for variant, run in ab.items()}
        pairs.append(dict(pair=key[0], condition=key[1], fps=key[2], order=result['order'],
                          runs=summary, candidate_minus_baseline={
                              k: summary['B'][k] - summary['A'][k] for k in summary['A']
                          }))
    return pairs


def grouped_summary(pairs):
    groups = {}
    for pair in pairs:
        key = f'{pair["condition"]}/{pair["fps"]}'
        groups.setdefault(key, []).append(pair['candidate_minus_baseline'])
    return {group: {key: distribution([pair[key] for pair in comparisons])
                    for key in comparisons[0]}
            for group, comparisons in groups.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('player', 'font', 'fixture', 'output'):
        parser.add_argument('--' + name, type=Path, required=True)
    parser.add_argument('--rate', type=int, choices=(25, 30), action='append')
    parser.add_argument('--condition', choices=CONDITIONS, action='append',
                        help='normal and hold by default; quiet is a no-image-draw diagnostic')
    parser.add_argument('--trace-off', action='store_true',
                        help='diagnose added trace overhead while keeping real display and audio')
    parser.add_argument('--pairs', type=int, choices=(1, 3, 4), default=3,
                        help='one pair is a smoke run, the default is three matched pairs')
    args = parser.parse_args()
    for name in ('player', 'font', 'fixture', 'output'):
        setattr(args, name, getattr(args, name).resolve())
    require(os.access(args.player, os.X_OK) and args.font.is_file(),
            'the player must be executable and the font must exist')
    rates = args.rate or [25, 30]
    conditions = args.condition or ['normal', 'hold']
    require(len(set(rates)) == len(rates) and len(set(conditions)) == len(conditions),
            'each rate and condition may appear once')
    require(not args.trace_off or set(conditions) <= {'normal', 'http'},
            'trace-off requires --condition normal or --condition http; hold and quiet trace by design')
    require(CPUS <= os.sched_getaffinity(0), 'CPUs 0–3 must be available for the matched run')
    os.sched_setaffinity(0, CPUS)
    planned = list(schedule(rates, args.pairs, conditions))
    assets = fixture_manifest(args.fixture, rates)
    args.output.mkdir()
    save(args.output / 'conditions.json', {
        'kernel': os.uname().release, 'cpu_affinity': sorted(os.sched_getaffinity(0)),
        'cgroup_cpu_max': (CGROUP / 'cpu.max').read_text().strip(),
        'cgroup_before': kernel_counters(), 'cgroup_scope': 'environment including other processes',
        'alsa_rate': cadence.RATE, 'llvmpipe_threads': 2,
        'player_sha256': sha(args.player.read_bytes()), 'font_sha256': sha(args.font.read_bytes()),
        'fixture_sha256': assets, 'callback_trace': not args.trace_off, 'schedule': planned,
    })
    subprocess.run(['gcc', '-O2', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC', '-o',
                    args.output / 'backend.so', AUDIO_GAP / 'trace_backend.c', '-ldl'], check=True)
    results = []
    for ordinal, trial in enumerate(planned, 1):
        run = run_trial(args, trial, ordinal)
        results.append(run)
        summary = trial_summary(run)
        callback_gap = summary.get('ui_callback_interval_max_ms', summary.get('legacy_ui_interval_max_ms'))
        print(f'{run["raw_directory"]}: {summary["frames_uploaded"]}/{run["video"]["frames_expected"]} '
              f'exact PTS/RGBA uploads, {summary["matched_pcm_frames"]} exact PCM frames, '
              f'{summary["inserted_silence_ms"]:.1f} ms inserted silence, '
              f'UI gap max {callback_gap:.1f} ms', flush=True)
        compared = paired_summary(results)
        save(args.output / 'summary.json', {
            'trials_completed': len(results), 'trials_planned': len(planned),
            'cgroup_after': kernel_counters(), 'pairs': compared,
            'paired_delta_distributions': grouped_summary(compared),
        })


if __name__ == '__main__':
    main()
