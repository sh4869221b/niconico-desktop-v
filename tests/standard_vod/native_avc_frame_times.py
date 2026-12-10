"""Join complete decoder timing traces with independent AVC picture identities."""
import argparse
from collections import Counter
import csv
from fractions import Fraction
import json
from pathlib import Path
import re
from statistics import median

from native_aac_tail import lane_bytes
from native_hd_soak import ffprobe


LIMIT_NS = 33_330_000
STAGES = ('syntax', 'reconstruction', 'motion', 'deblock', 'crop', 'planes',
          'luma', 'chroma', 'reference_copy', 'blend')


def picture_types(data, packets):
    frames = ffprobe(data, '-show_frames', '-show_entries', 'frame=pts,pict_type')['frames']
    by_pts = {int(frame['pts']): frame['pict_type'] for frame in frames}
    assert len(by_pts) == len(packets) == len(frames)
    for packet in packets:
        if by_pts[packet['pts']] != 'I':
            continue
        # The synthetic AVC tracks use four-byte NAL lengths. Inspect the
        # original packet bytes to distinguish IDR slices from other I slices.
        start = int(packet['pos'])
        end = start + int(packet['size'])
        assert 0 <= start < end <= len(data)
        pos, idr = start, False
        while pos < end:
            assert end - pos >= 4
            size = int.from_bytes(data[pos:pos + 4], 'big')
            pos += 4
            assert 0 < size <= end - pos
            idr |= data[pos] & 31 == 5
            pos += size
        if idr:
            by_pts[packet['pts']] = 'IDR'
    return by_pts


def summary(values):
    ordered = sorted(values)
    over_budget = sum(n > LIMIT_NS for n in values)
    return {
        'frames': len(values),
        'fps': len(values) * 1e9 / sum(values),
        'p95_ms': ordered[(95 * len(values) + 99) // 100 - 1] / 1e6,
        'max_ms': ordered[-1] / 1e6,
        'over_33_33_ms': over_budget,
        'over_33_33_pct': over_budget * 100 / len(values),
    }


def read_trace(path, packets):
    with path.open(newline='') as trace:
        rows = [{key: int(value) for key, value in row.items()} for row in csv.DictReader(trace)]
    assert [(r['dts'], r['pts']) for r in rows] == [(p['dts'], p['pts']) for p in packets]
    assert all(r['avc_ns'] > 0 for r in rows)
    return rows


def analyze(root, traces, stage_trace):
    data = lane_bytes(root / 'hls', '0')
    source = ffprobe(data, '-show_packets', '-show_streams',
                    '-show_entries', 'packet=pts,dts,pos,size:stream=time_base')
    packets = source['packets']
    time_base = Fraction(source['streams'][0]['time_base'])
    types = picture_types(data, packets)
    origin = min(types)
    all_runs, top_sets, over_sets = [], [], []
    for path in traces:
        rows = read_trace(path, packets)
        durations = [r['avc_ns'] for r in rows]
        deadline_lags = []
        elapsed = 0
        for row in rows:
            elapsed += row['avc_ns']
            deadline_lags.append(Fraction(elapsed, 10**9) - (row['pts'] - origin) * time_base)
        top = sorted(rows, key=lambda r: r['avc_ns'], reverse=True)[:(len(rows) + 19) // 20]
        top_sets.append({r['pts'] for r in top})
        over_sets.append({r['pts'] for r in rows if r['avc_ns'] > LIMIT_NS})
        all_runs.append({
            'trace': str(path), **summary(durations),
            'by_picture': {kind: summary([r['avc_ns'] for r in rows if types[r['pts']] == kind])
                           for kind in sorted(set(types.values()))},
            'slowest_pts_ticks': top[0]['pts'],
            'ideal_initial_delay_ms': float(max(0, *deadline_lags) * 1000),
        })
    persistent = set.intersection(*top_sets)
    over_in_every_run = set.intersection(*over_sets)
    result = {
        'runs': all_runs,
        'common_slowest_5_percent': dict(Counter(types[p] for p in persistent)),
        'common_slowest_pts_ticks': sorted(persistent),
        'common_over_33_33_ms': dict(Counter(types[p] for p in over_in_every_run)),
    }
    if stage_trace:
        matches = re.findall(r'^stage_frame=(-?\d+) \[([\d, ]+)\]$', stage_trace.read_text(), re.M)
        stages = {int(pts): [int(value) for value in values.split(',')] for pts, values in matches}
        assert stages.keys() == types.keys()
        assert all(len(row) == len(STAGES) for row in stages.values())
        groups = {
            'slowest_5_percent_in_every_run': persistent,
            'b_over_33_33_ms_in_every_run': {p for p in over_in_every_run if types[p] == 'B'},
        }
        groups.update({kind: {p for p, t in types.items() if t == kind} for kind in set(types.values())})
        result['median_stage_ms'] = {
            group: {name: median(stages[pts][j] for pts in ids) / 1e6 for j, name in enumerate(STAGES)}
            for group, ids in groups.items() if ids
        }
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('fixture', type=Path)
    parser.add_argument('traces', nargs='+', type=Path)
    parser.add_argument('--stages', type=Path)
    args = parser.parse_args()
    print(json.dumps(analyze(args.fixture, args.traces, args.stages), indent=2, sort_keys=True))


if __name__ == '__main__':
    main()
