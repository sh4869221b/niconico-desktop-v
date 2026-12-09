"""Compare a block null clock and an elapsed-time null clock in the same GUI."""

from argparse import ArgumentParser
from collections import Counter
from pathlib import Path
import statistics

from windows_b_dependent import references
from windows_b_gui import SHORT_MANIFEST, b_picture_ids, endurance_fixture
from windows_frame_chain import B_SHA, COUNT, FPS, digest, summarize_chain
from windows_presentation import Desktop, RATE, Trace, play
from windows_presentation_compare import fixture_digest, report
from x264_local_coverage import MOTION, generate

NS = 1_000_000_000
TOTAL = 32 * RATE


def timing(folder, mode):
    trace = Trace(folder / 'frames.tsv')
    trace.poll()
    assert trace.last('clock_compare') == [mode]
    ticks = [list(map(int, row)) for row in trace.events['clock_tick']]
    draws = [list(map(int, row)) for row in trace.events['clock_draw']]
    controls = [list(map(int, row)) for row in trace.events['clock_control']]
    assert 0 < len(ticks) < 65_536 and 0 < len(draws) < 16_384
    assert [row[0] for row in controls] == [0, 1], controls
    pause = controls[0][2] + 50_000_000
    resume = controls[1][2]
    assert not any(pause <= at < resume for at, _, _, _ in ticks)
    paused = {read for at, read in draws if pause <= at < resume}
    assert len(paused) == 1, paused
    read = 0
    headroom = []
    for _, cursor, batch, eligible_ns in ticks:
        assert 0 < batch <= 1024
        read += batch
        assert cursor == read
        if mode == 'elapsed':
            unused = eligible_ns * RATE // NS - read
            assert unused >= 0
            headroom.append(unused)
    assert read == TOTAL
    intervals = []
    jumps = []
    for (prev, previous), (now, current) in zip(draws, draws[1:]):
        assert now >= prev and current >= previous
        if 0 < previous < TOTAL and (now < pause or prev >= resume):
            intervals.append((now - prev) / 1e6)
            jumps.append(current - previous)
    return dict(
        actual_audio_ticks=len(ticks), max_tick_samples=max(row[2] for row in ticks),
        audio_samples_at_both_pause_checks=next(iter(paused)),
        draw_callbacks=len(intervals), draw_gap_p95_ms=statistics.quantiles(intervals, n=100)[94],
        draw_gap_max_ms=max(intervals), draw_gaps_at_least_40ms=sum(i >= 40 for i in intervals),
        draw_clock_max_jump=max(jumps), draw_clock_jumps_at_least_1920=sum(i >= 1920 for i in jumps),
        minimum_elapsed_credit_headroom_samples=min(headroom) if headroom else None,
        elapsed_credit_headroom_at_eof_samples=headroom[-1] if headroom else None,
    )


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
    report(dict(fixture_sha256=digest(hashes), picture_types=types))
    desktop = Desktop()
    for trial, mode in enumerate(('block', 'elapsed', 'elapsed', 'block'), 1):
        folder = root / f'clock-{trial}'
        result = play(desktop, root / 'NiconicoDesktopV.exe', root / 'NotoSansCJKjp-Regular.otf',
                      fixture / 'master.m3u8', folder, FPS, software=True,
                      capture_paused_palette=False, capture_screen=False, frame_trace=True,
                      report_ids=True, settle_seconds=.25, clock_compare=mode)
        assert result['result'] == 'complete', result
        assert result['pcm_consumed_frames'] == TOTAL and result['paused_clock_span_frames'] == 0
        chain = summarize_chain(folder, result, selected, False)
        assert chain['queued'] == COUNT, chain
        expired = chain['expiration_timing']
        report(dict(trial=trial, mode=mode, **result, **timing(folder, mode),
                    expired_before_previous_take=chain['counts'].get('expired_queued_before_previous_take', 0),
                    expired_cursor_jumps=dict(Counter(row[6] - row[5] for row in expired)),
                    expired_ids=[row[0] for row in expired],
                    expired_details=expired, present_returns=chain['present_returns']))
    assert fixture_digest(fixture) == hashes


if __name__ == '__main__':
    main()
