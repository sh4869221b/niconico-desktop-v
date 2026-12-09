"""Linux X11/EGL boundary timing for the scalar --loopback-player profile."""
import argparse
import json
import os
from pathlib import Path
import subprocess
from types import SimpleNamespace

import cadence_window as cadence
import ui_deadlines as ui
from benchmark import distribution, require, sha

MS = 1_000_000
HOLD_SWAP = 125
OPERATIONS = ('x_open', 'x_query', 'x_pending', 'x_flush', 'x_poll',
              'sleep', 'egl_swap', 'hold')
NATIVE_COLUMNS = ('start', 'end', 'cpu_start', 'cpu_end', 'requested', 'result')


def load_probe(path):
    header, *lines = path.read_text().splitlines()
    tag, count, dropped, tid, launched = header.split('\t')
    require(tag == 'native-frame-v1' and int(count) == len(lines) and int(dropped) == 0,
            f'{path}: missing or overflowing native records')
    rows = []
    for line in lines:
        kind, *fields = line.split('\t')
        require(kind in OPERATIONS and len(fields) == len(NATIVE_COLUMNS),
                f'{path}: invalid native record {line}')
        row = dict(kind=kind, **dict(zip(NATIVE_COLUMNS, map(int, fields))))
        require(row['start'] <= row['end'] and row['cpu_start'] <= row['cpu_end'],
                f'{path}: nonmonotonic timestamp')
        rows.append(row)
    require(all(a['end'] <= b['start'] for a, b in zip(rows, rows[1:])),
            f'{path}: native calls overlap or were captured on different threads')
    require(any(r['kind'] == 'x_open' and r['result'] == 1 for r in rows),
            f'{path}: no successful XOpenDisplay recorded')
    require(all(r['result'] == 1 for r in rows if r['kind'] in ('egl_swap', 'x_query')),
            f'{path}: failed EGL swap or X attributes request')
    return dict(ui_tid=int(tid), launched_ns=int(launched), rows=rows)


def partition(start, end, rows):
    """Clip native wall spans to the gap and leave the remaining time unattributed."""
    wall, cpu = {}, {}
    swaps = 0
    for row in rows:
        overlap = min(end, row['end']) - max(start, row['start'])
        if overlap > 0:
            kind = row['kind']
            wall[kind] = wall.get(kind, 0) + overlap
            if start <= row['start'] and row['end'] <= end:
                cpu[kind] = cpu.get(kind, 0) + row['cpu_end'] - row['cpu_start']
                swaps += kind == 'egl_swap'
    residual = end - start - sum(wall.values())
    require(residual >= 0, 'negative wall residual in clock join')
    wall['residual'] = residual
    return ({key: value / MS for key, value in wall.items()},
            {key: value / MS for key, value in cpu.items()}, swaps)


def analyze(events, run, probe, mode):
    ticks = [dict(zip(ui.TICK_KEYS, map(int, row)))
             for row in cadence.parse_entries(events, 'deadline-tick')]
    start = next(tick for tick in ticks if tick['cursor_ns'] > 0)
    eof = next(tick for tick in ticks if tick['cursor_ns'] >= cadence.TOTAL_NS)
    rows = probe['rows'] if probe else []
    creates = [row for row in rows if row['kind'] == 'x_open' and row['result'] == 1]
    intervals = []
    for before, after in zip(ticks, ticks[1:]):
        if after['tick'] > eof['tick']:
            break
        gap_start, gap_end = before['outer_end'], after['outer_start']
        parts, call_cpu, swaps = partition(gap_start, gap_end, rows) if probe else ({}, {}, None)
        intervals.append(dict(before_tick=before['tick'], after_tick=after['tick'],
                              previous_cursor_ns=before['cursor_ns'], cursor_ns=after['cursor_ns'],
                              starts_ms=(after['outer_start'] - before['outer_start']) / MS,
                              outside_ms=(gap_end - gap_start) / MS,
                              previous_outer_ms=(gap_start - before['outer_start']) / MS,
                              outside_thread_cpu_ms=(after['cpu_start'] - before['cpu_end']) / MS,
                              outside_parts_ms=parts,
                              whole_call_cpu_ms=call_cpu, complete_swaps=swaps))
    phases = {
        'pre_media': [gap for gap in intervals if gap['after_tick'] <= start['tick']],
        'playback': [gap for gap in intervals if gap['before_tick'] >= start['tick']],
    }
    reports = {}
    for phase, gaps in phases.items():
        ranked = sorted(gaps, key=lambda gap: gap['outside_ms'], reverse=True)
        reports[phase] = {
            **{column: distribution([gap[column] for gap in gaps])
               for column in ('starts_ms', 'outside_ms', 'outside_thread_cpu_ms')},
            'outside_parts_ms': {kind: distribution([gap['outside_parts_ms'][kind] for gap in gaps
                                                      if kind in gap['outside_parts_ms']])
                                 for kind in (*OPERATIONS, 'residual')},
            'longest': ranked[:8],
        }
    deadline_windows = {}
    by_after = {gap['after_tick']: gap for gap in intervals}
    for window in run['ui_callbacks']['deadline_windows']:
        crossed = next(tick for tick in window['callbacks'] if tick['cursor_ns'] >= window['pts_ns'])
        crossed_gap = by_after.get(crossed['tick'])
        if crossed_gap is None:
            continue
        frame = window['frame']
        taken = window['segment']['accept_ns']
        deadline_windows[frame] = {
            **crossed_gap, 'page_accepted_before_gap': taken <= ticks[crossed_gap['before_tick']]['outer_end'],
            'phase': 'playback' if crossed_gap['before_tick'] >= start['tick'] else 'pre_media',
        }
    result = {'mode': mode, 'phases': reports, 'deadline_windows': deadline_windows,
              'first_positive_cursor_tick': start['tick'], 'eof_tick': eof['tick']}
    if not probe:
        return result

    for name in ('egl_swap', 'x_query', 'x_pending', 'x_flush'):
        observed = sum(row['kind'] == name and ticks[0]['outer_start'] <= row['start'] <= eof['outer_end']
                       for row in rows)
        require(observed >= eof['tick'], f'{name}: missing native coverage ({observed} calls)')
    counts = [gap['complete_swaps'] for gap in phases['playback']]
    result['playback_swap_counts_per_gap'] = {count: counts.count(count) for count in sorted(set(counts))}

    result['window_init_ms'] = (ticks[0]['outer_start'] - creates[0]['start']) / MS
    result['window_init_parts_ms'] = partition(creates[0]['start'], ticks[0]['outer_start'], rows)[0]
    result['probe_to_first_callback_ms'] = (ticks[0]['outer_start'] - probe['launched_ns']) / MS
    result['counts'] = {kind: sum(row['kind'] == kind for row in rows) for kind in OPERATIONS}
    holds = [r for r in rows if r['kind'] == 'hold']
    require(len(holds) == int(mode == 'hold'), f'{mode}: incorrect delay count')
    if holds:
        injected = holds[0]
        require(injected['result'] == 0 and injected['end'] - injected['start'] >= 58 * MS and
                start['outer_end'] < injected['start'] < eof['outer_start'],
                'delay must have completed exactly once during steady playback')
        matches = [gap for gap in phases['playback']
                   if gap['outside_parts_ms'].get('hold', 0) >= 58]
        require(len(matches) == 1 and matches[0]['outside_thread_cpu_ms'] < 20,
                'controlled native delay failed clock alignment or wall/CPU separation')
        result['controlled'] = matches[0]
    return result


def plan(rates, pairs, holds):
    for pair in range(1, pairs + 1):
        order = ['detached', 'attached'] if pair % 2 else ['attached', 'detached']
        for rate in rates if pair % 2 else reversed(rates):
            for mode in order:
                yield pair, rate, mode
    for pair in range(1, holds + 1):
        yield pair, 30, 'hold'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ('player', 'font', 'fixture', 'output'):
        parser.add_argument('--' + key, required=True, type=Path)
    parser.add_argument('--pairs', default=3, type=int, choices=(1, 3))
    parser.add_argument('--holds', default=3, type=int, choices=(0, 1, 3))
    parser.add_argument('--rate', type=int, choices=(25, 30), action='append')
    args = parser.parse_args()
    for key in ('player', 'font', 'fixture', 'output'):
        setattr(args, key, getattr(args, key).resolve())
    require(os.access(args.player, os.X_OK) and args.font.is_file(), 'missing player or font')
    require(ui.CPUS <= os.sched_getaffinity(0), 'CPUs 0–3 must be available')
    os.sched_setaffinity(0, ui.CPUS)
    rates = args.rate or [25, 30]
    require(len(set(rates)) == len(rates), 'each rate can appear once')
    manifest = ui.fixture_manifest(args.fixture, sorted(set(rates + ([30] if args.holds else []))))
    args.output.mkdir()
    compiler = ['gcc', '-O2', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC']
    native = args.output / 'native.so'
    subprocess.run([*compiler, '-o', native, Path(__file__).with_name('native_frame_probe.c'), '-ldl'],
                   check=True)
    subprocess.run([*compiler, '-o', args.output / 'backend.so',
                    ui.AUDIO_GAP / 'trace_backend.c', '-ldl'], check=True)
    schedule = list(plan(rates, args.pairs, args.holds))
    ui.save(args.output / 'conditions.json', {
        'kernel': os.uname().release, 'cgroup_cpu_max': (ui.CGROUP / 'cpu.max').read_text().strip(),
        'affinity': sorted(ui.CPUS), 'fixture_sha256': manifest, 'player_sha256': sha(args.player.read_bytes()),
        'llvmpipe_threads': 2, 'font_sha256': sha(args.font.read_bytes()),
        'schedule': schedule, 'control_swap_ordinal': HOLD_SWAP,
    })
    options = SimpleNamespace(**vars(args), trace_off=False)
    results = []
    for ordinal, (pair, rate, mode) in enumerate(schedule, 1):
        test_probe = args.output / f'native-{ordinal:02d}.tsv'
        attach = mode != 'detached'
        environment = {'NICO_NATIVE_TIMING_EXE': str(args.player),
                       'NICO_NATIVE_TIMING_OUTPUT': str(test_probe),
                       'NICO_NATIVE_TIMING_HOLD_SWAP': str(HOLD_SWAP if mode == 'hold' else 0)}
        # A selects the existing scalar converter. It is identical in all trials.
        trial = dict(pair=pair, fps=rate, condition='normal', order=mode, variant='A')
        run = ui.run_trial(options, trial, ordinal, test_environment=environment,
                           test_preload=(native,) if attach else ())
        folder = args.output / run['raw_directory']
        events = json.loads((folder / 'events.json').read_text())
        require(test_probe.is_file() == attach, f'{mode}: missing or unexpected native trace')
        report = analyze(events, run, load_probe(test_probe) if attach else None, mode)
        ui.save(folder / 'native_metrics.json', report)
        summary = ui.trial_summary(run)
        result = dict(pair=pair, fps=rate, mode=mode, **summary, native=report,
                      throttled=run['process']['cgroup_delta'].get('nr_throttled'))
        results.append(result)
        ui.save(args.output / 'summary.json', dict(completed=len(results), planned=len(schedule), trials=results))
        print(f'{mode} {rate} fps pair {pair}: {summary["missing_video_frames"]} omitted, '
              f'{summary["inserted_silence_ms"]:.1f} ms inserted, '
              f'{report["phases"]["playback"]["outside_ms"]["max"]:.1f} ms max outside', flush=True)


if __name__ == '__main__':
    main()
