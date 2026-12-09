"""Correlate the queue, UI and DXGI return for each synthetic frame."""

from argparse import ArgumentParser
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import statistics

from endurance_fixture import generate as generate_ip
from windows_b_dependent import references
from windows_b_gui import SHORT_MANIFEST, b_picture_ids, endurance_fixture
from windows_presentation import Desktop, Trace, play
from windows_presentation_compare import fixture_digest, report
from x264_local_coverage import MOTION, generate

FPS = 25
COUNT = 800
B_SHA = '9fe787d62ba0470da152c795ff04ed6fdebde7dd5ed5b76524caa0463bc0be1a'


def digest(files):
    return sha256(json.dumps(files, sort_keys=True).encode()).hexdigest()


def summarize_chain(folder, result, selected_ids, capture):
    trace = Trace(folder / 'frames.tsv')
    trace.poll()
    rows = [list(map(int, fields)) for fields in trace.events['frame_chain']]
    assert rows, 'no frame trace written'
    missing = dict(not_queued=[], queued_without_take=[], expired=[], selected_without_upload=[],
                   uploaded_without_canvas=[], canvas_without_present=[], present_nonzero=[],
                   present_without_desktop_sample=[])
    remaining = set(range(1, COUNT + 1))
    counts = Counter()
    expiration_timing = []
    upload = []
    present = []
    observed = set(result.pop('desktop_picture_ids'))
    for (number, pts, deadline, queued, queued_cursor, taken, take_cursor,
         previous, previous_cursor, expired, upload_begin, upload_end, canvas, begin, end, status) in rows:
        remaining.remove(number)
        assert queued and deadline - pts == 1920
        if not taken:
            missing['queued_without_take'].append(number)
            continue
        assert queued <= taken and take_cursor >= pts, (number, pts, take_cursor)
        if expired:
            assert take_cursor >= deadline and not (upload_end or canvas or begin or end)
            missing['expired'].append(number)
            counts['expired_arrived_before_deadline'] += queued_cursor < deadline
            counts['expired_queued_before_previous_take'] += bool(previous and queued <= previous)
            counts['expired_deadline_window_skipped'] += bool(
                previous and queued <= previous and previous_cursor < pts)
            expiration_timing.append([number, number in selected_ids, queued_cursor, pts, deadline,
                                      previous_cursor, take_cursor, round((taken - previous) / 1e6, 3)
                                      if previous else None])
            continue
        assert take_cursor < deadline
        counts['selected'] += 1
        if not upload_end:
            missing['selected_without_upload'].append(number)
        else:
            assert taken <= upload_begin <= upload_end
            upload.append((upload_end - upload_begin) / 1e6)
        if upload_end and not canvas:
            missing['uploaded_without_canvas'].append(number)
        if canvas:
            counts['canvas'] += 1
            if not end:
                missing['canvas_without_present'].append(number)
            else:
                assert upload_end <= canvas <= begin <= end
                present.append((end - begin) / 1e6)
                if status != 0:
                    missing['present_nonzero'].append([number, status])
                elif capture and number not in observed:
                    missing['present_without_desktop_sample'].append(number)
    missing['not_queued'] = sorted(remaining)
    assert counts['canvas'] == result['canvas_committed_pictures'], (counts, result)
    return dict(
        queued=len(rows), counts=dict(counts), present_returns=len(present),
        upload_p95_max_ms=[statistics.quantiles(upload, n=100, method='inclusive')[94], max(upload)],
        present_p95_max_ms=[statistics.quantiles(present, n=100, method='inclusive')[94], max(present)],
        missing_ids=missing, expiration_fields=['id', 'is_b', 'queued_cursor', 'pts', 'deadline',
                                                 'previous_cursor', 'take_cursor', 'take_gap_ms'],
        expiration_timing=expiration_timing,
    )


def trial(desktop, root, fixture, label, number, trace_enabled, capture, selected):
    folder = root / f'{label}-{number}'
    result = play(desktop, root / 'NiconicoDesktopV.exe', root / 'NotoSansCJKjp-Regular.otf',
                  fixture / 'master.m3u8', folder, FPS, software=True, capture_paused_palette=False,
                  capture_screen=capture, frame_trace=trace_enabled, report_ids=trace_enabled,
                  settle_seconds=.25)
    assert result['result'] == 'complete', result
    if trace_enabled:
        chain = summarize_chain(folder, result, selected, capture)
        report(dict(fixture=label, trial=number, chain=chain))
    report(dict(fixture=label, trial=number, frame_trace=trace_enabled, capture=capture, **result))


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    root = parser.parse_args().root.resolve()
    short = root / 'source-b'
    generate(short, MOTION, 'veryfast', '')
    for playlist in (short / 'hls').rglob('*.m3u8'):
        playlist.write_bytes(playlist.read_text(encoding='ascii').encode('ascii'))
    _, _, hashes = references(short, require_original=True)
    assert digest(hashes) == SHORT_MANIFEST
    fixture = root / 'B'
    video, ref, _ = endurance_fixture(short, fixture)
    selected, types = b_picture_ids(video, len(ref))
    hashes = fixture_digest(fixture)
    assert digest(hashes) == B_SHA, digest(hashes)
    report(dict(fixture='B', sha256=digest(hashes), picture_types=types))
    desktop = Desktop()
    modes = ((False, False), (True, False), (True, True))
    for number, (trace_enabled, capture) in enumerate(modes + modes[::-1], 1):
        trial(desktop, root, fixture, 'B', number, trace_enabled, capture, selected)
    assert fixture_digest(fixture) == hashes

    fixture = root / 'IP'
    generate_ip(fixture, FPS)
    hashes = fixture_digest(fixture)
    report(dict(fixture='IP', sha256=digest(hashes)))
    trial(desktop, root, fixture, 'IP', 1, True, False, set())
    assert fixture_digest(fixture) == hashes


if __name__ == '__main__':
    main()
