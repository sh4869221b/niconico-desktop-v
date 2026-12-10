"""Compare headless paced A/V against FFmpeg and model a finite video-only queue."""

import argparse
import csv
from itertools import accumulate
import json
from pathlib import Path
import re

from native_aac_tail import lane_bytes
from native_hd_soak import describe_input, ffprobe, frame_hashes
from verify import oracle
from verify_seek import assert_pcm_reference, video_rows


NS = 1_000_000_000
VIDEO_SCALE = 15360
AUDIO_SCALE = 48000


def read_rows(path):
    with path.open(newline='') as stream:
        return [{key: int(value) for key, value in row.items()} for row in csv.DictReader(stream)]


def nticks(ticks, scale):
    return ticks * NS // scale


def order_gates(pts):
    """Last decode index needed to advance the display cursor to each PTS."""
    assert len(pts) == len(set(pts))
    return list(accumulate(sorted(range(len(pts)), key=pts.__getitem__), max))


def ideal_lateness(costs, gates, offsets, capacity, lead):
    # Stop before issuing another AU until one display consumer releases a slot.
    # The display cursor is monotonic, so each release is the later of its
    # deadline and the decode completion of the last prerequisite in the prefix.
    completed = []
    for i, cost in enumerate(costs):
        available = completed[-1] if completed else 0
        if i >= capacity:
            release = i - capacity
            gate = gates[release]
            assert gate < i, 'capacity cannot hold the reference rearrangement'
            available = max(available, lead + offsets[release], completed[gate])
        completed.append(available + cost)
    return [max(0, completed[gate] - lead - offset) for gate, offset in zip(gates, offsets)]


def ideal_min_start(costs, gates, offsets, capacity):
    # After this upper bound, playback starts with every slot idle and filled.
    # Delaying a full queue further only translates its remaining schedule.
    high = sum(costs[:capacity])
    if any(ideal_lateness(costs, gates, offsets, capacity, high)):
        return None
    low = 0
    while low < high:
        middle = (low + high) // 2
        if any(ideal_lateness(costs, gates, offsets, capacity, middle)):
            low = middle + 1
        else:
            high = middle
    return low


def timing_summary(rows, expected, scale, origin, startup):
    assert [(r['dts'], r['pts'], r['duration']) for r in rows] == expected
    assert all(r['scale'] == scale for r in rows)
    previous = 0
    for row in rows:
        assert row['deadline_ns'] == startup + nticks(row['pts'], scale) - origin
        assert 0 < row['decode_ns'] <= row['ready_ns'] <= row['consume_ns']
        assert row['consume_ns'] >= max(previous, row['deadline_ns'])
        previous = row['consume_ns']
    starved = [r['ready_ns'] > r['deadline_ns'] for r in rows]
    delays = sorted(r['consume_ns'] - r['deadline_ns'] for r in rows)
    decode_gate = list(accumulate((r['decode_ns'] for r in rows), max))
    decode_misses = sum(end > r['deadline_ns'] for end, r in zip(decode_gate, rows, strict=True))
    own_decode_misses = sum(r['decode_ns'] > r['deadline_ns'] for r in rows)
    # Timestamp counterfactual. Keep all measured decode/scheduler time and
    # move later completions earlier by the recorded waits for a free slot.
    without_credit_wait = {}
    total_credit_wait = 0
    for row in sorted(rows, key=lambda item: item['dts']):
        total_credit_wait += row['credit_wait_ns']
        without_credit_wait[row['pts']] = row['decode_ns'] - total_credit_wait
    no_wait_gate = accumulate((without_credit_wait[r['pts']] for r in rows), max)
    no_wait_misses = sum(end > r['deadline_ns'] for end, r in zip(no_wait_gate, rows, strict=True))
    assert 0 <= no_wait_misses <= decode_misses <= sum(starved)
    assert 0 <= own_decode_misses <= decode_misses
    summary = {
        'frames': len(rows),
        'not_display_ready_at_pts': sum(starved),
        'own_decode_after_pts': own_decode_misses,
        'decode_gate_late_subtracting_credit_waits': no_wait_misses,
        'earlier_pts_decode_after_pts': decode_misses - own_decode_misses,
        'published_late_after_decode_gate': sum(starved) - decode_misses,
        'starvation_episodes': sum(miss and not prev for prev, miss in zip([False] + starved, starved)),
        'consume_late_gt_1ms': sum(delay > 1_000_000 for delay in delays),
        'consume_late_p95_ms': delays[(95 * len(delays) + 99) // 100 - 1] / 1e6,
        'consume_late_max_ms': delays[-1] / 1e6,
        'credit_waits': sum(r['credit_wait_ns'] > 0 for r in rows),
        'credit_wait_ms': sum(r['credit_wait_ns'] for r in rows) / 1e6,
        'reorder_pending_at_publish_max': max(r['reorder_pending'] for r in rows),
    }
    if 'decode_wall_ns' in rows[0]:
        summary['decoder_wall_ms'] = sum(r['decode_wall_ns'] for r in rows) / 1e6
    if any(r.get('decode_cpu_ns', 0) for r in rows):
        p95_index = (95 * len(rows) + 99) // 100 - 1
        assert all(0 < r['decode_cpu_ns'] <= r['decode_wall_ns'] for r in rows)
        summary.update({
            'decoder_cpu_ms': sum(r['decode_cpu_ns'] for r in rows) / 1e6,
            'decoder_wall_ms': sum(r['decode_wall_ns'] for r in rows) / 1e6,
            'decoder_cpu_p95_ms': sorted(r['decode_cpu_ns'] for r in rows)[p95_index] / 1e6,
            'decoder_wall_p95_ms': sorted(r['decode_wall_ns'] for r in rows)[p95_index] / 1e6,
        })
    return summary


def cpu_measurements(log, summary):
    match = re.search(r'wall_ns=(\d+) video_cpu=(-?\d+) audio_cpu=(-?\d+)', log)
    if not match:
        return
    wall, video_cpu, audio_cpu = map(int, match.groups())
    summary.update(wall_ms=wall / 1e6, video_cpu=video_cpu, audio_cpu=audio_cpu)
    for lane in ('video', 'audio'):
        match = re.search(
            rf'{lane}_worker_cpu_ns=(\d+) {lane}_input_cpu_ns=(\d+) '
            rf'{lane}_input_wall_ns=(\d+) {lane}_sink_cpu_ns=(\d+)', log)
        worker, input_cpu, input_wall, sink = map(int, match.groups())
        summary[lane].update(
            worker_cpu_ms=worker / 1e6, input_cpu_ms=input_cpu / 1e6,
            input_wall_ms=input_wall / 1e6, sink_cpu_ms=sink / 1e6,
        )


def compare_isolated(run, lane, expected):
    rows = read_rows(run / f'{lane}-paced.csv')
    assert [(r['dts'], r['pts'], r['duration']) for r in rows] == expected
    assert not read_rows(run / f'{"audio" if lane == "video" else "video"}-paced.csv')
    summary = {'run': run.name, 'video': {}, 'audio': {}}
    summary[lane].update(
        frames=len(rows), decoder_cpu_ms=sum(r['decode_cpu_ns'] for r in rows) / 1e6,
        decoder_wall_ms=sum(r['decode_wall_ns'] for r in rows) / 1e6,
    )
    cpu_measurements(run.with_suffix('.log').read_text(), summary)
    return summary


def compare_run(run, video_ref, audio_ref, video_hashes, audio_pcm, dimensions=(1280, 720)):
    log = run.with_suffix('.log').read_text()
    startup, capacity, audio_cap = map(
        int, re.search(r'startup_ns=(\d+) capacity=(\d+) audio_capacity=(\d+)', log).groups())
    peak_rss = int(re.search(r'peak_rss_KiB=(\d+)', log)[1])
    video = read_rows(run / 'video-paced.csv')
    audio = read_rows(run / 'audio-paced.csv')
    origin = min(nticks(video_ref[0][1], VIDEO_SCALE), nticks(audio_ref[0][1], AUDIO_SCALE))
    expected_video = [(dts, pts, duration) for dts, pts, duration in video_ref]
    summary = {
        'run': run.name, 'capacity': capacity, 'audio_capacity': audio_cap,
        'startup_ms': startup / 1e6, 'peak_rss_kib': peak_rss,
        'video_and_audio_payload_cap_bytes': capacity * dimensions[0] * dimensions[1] * 3 // 2 + audio_cap * 4096,
        'video': timing_summary(video, expected_video, VIDEO_SCALE, origin, startup),
        'audio': timing_summary(audio, audio_ref, AUDIO_SCALE, origin, startup),
    }
    cpu_measurements(log, summary)
    # Compare relative A/V consumption lag at the video PTS, independent of the
    # nominal offset between a video instant and its containing AAC block.
    a = 0
    skew = []
    for pic in video:
        while a + 1 < len(audio) and audio[a + 1]['deadline_ns'] <= pic['deadline_ns']:
            a += 1
        if (audio[a]['deadline_ns'] <= pic['deadline_ns']
                < audio[a]['deadline_ns'] + nticks(1024, AUDIO_SCALE) + 1):
            lateness = pic['consume_ns'] - pic['deadline_ns']
            audio_lateness = audio[a]['consume_ns'] - audio[a]['deadline_ns']
            skew.append(abs(lateness - audio_lateness))
    summary['sink_delay_difference_max_ms'] = max(skew) / 1e6
    if (run / 'video.sha256').exists():
        assert video_rows(run / 'video.sha256') == list(zip(
            [pts for _, pts, _ in video_ref], video_hashes, strict=True))
        actual = (run / 'audio.s16le').read_bytes()
        assert len(actual) == len(audio_pcm) == len(audio_ref) * 4096
        _, difference = assert_pcm_reference(actual, audio_pcm)
        assert difference <= 1
        summary['oracle_pixels'] = len(video_hashes)
        summary['oracle_pcm_max_lsb'] = difference
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('fixture', type=Path)
    parser.add_argument('--run', type=Path, action='append', default=[])
    parser.add_argument('--avc-only', type=Path, action='append', default=[])
    parser.add_argument('--aac-only', type=Path, action='append', default=[])
    parser.add_argument('--costs', type=Path, action='append', default=[])
    args = parser.parse_args()
    gop = int(args.fixture.name.split('-')[1].removesuffix('s'))
    video, packets = describe_input(args.fixture, gop)
    info, = ffprobe(video, '-show_entries', 'stream=width,height')['streams']
    dimensions = (info['width'], info['height'])
    dts_order = [(p['dts'], p['pts'], p['duration']) for p in packets]
    video_ref = sorted(dts_order, key=lambda row: row[1])
    audio_ref, _, audio_pcm = oracle(lane_bytes(args.fixture / 'hls', 'Tone'), 'audio', AUDIO_SCALE)
    origin = min(nticks(video_ref[0][1], VIDEO_SCALE), nticks(audio_ref[0][1], AUDIO_SCALE))
    hashes = frame_hashes(video, len(video_ref)) if any(
        (run / 'video.sha256').exists() for run in args.run) else []
    gates = order_gates([pts for _, pts, _ in dts_order])
    offsets = [nticks(pts, VIDEO_SCALE) - origin for _, pts, _ in video_ref]
    models = []
    for path in args.costs:
        rows = read_rows(path)
        assert [(r['dts'], r['pts']) for r in rows] == [(dts, pts) for dts, pts, _ in dts_order]
        costs = [r['avc_ns'] for r in rows]
        assert all(cost > 0 for cost in costs)
        for cap in (4, 8, 12):
            lead = sum(costs[:cap])
            delays = ideal_lateness(costs, gates, offsets, cap, lead)
            minimum = ideal_min_start(costs, gates, offsets, cap)
            models.append({
                'costs': str(path), 'capacity': cap, 'prefill_ms': lead / 1e6,
                'minimum_zero_late_start_ms': None if minimum is None else minimum / 1e6,
                'video_late_at_prefill': sum(delay > 0 for delay in delays),
                'video_max_late_ms': max(delays) / 1e6,
            })
    print(json.dumps({
        'video_frames': len(video_ref), 'audio_units': len(audio_ref),
        'minimum_video_slots_for_reorder': 1 + max(idx - i for i, idx in enumerate(gates)),
        'ideal_video_only': models,
        'avc_only': [compare_isolated(run, 'video', video_ref) for run in args.avc_only],
        'aac_only': [compare_isolated(run, 'audio', audio_ref) for run in args.aac_only],
        'wall_clock_av': [compare_run(run, video_ref, audio_ref, hashes, audio_pcm, dimensions) for run in args.run],
    }, indent=2))


if __name__ == '__main__':
    main()
