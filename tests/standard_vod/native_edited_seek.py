"""Verify edited fMP4 HLS seek candidates against continuous V and FFmpeg."""

import argparse
from fractions import Fraction
import hashlib
import json
import math
from pathlib import Path
import subprocess
import tempfile
from zipfile import ZipFile

from native_aac_tail import generate, lane_bytes, short_tail_duration, verify
from verify import item, oracle, unpack_u32
from verify_seek import assert_pcm_reference, packets, video_rows

VIDEO_RATE = 15360
AUDIO_RATE = 48000


def bounds(root, suffix, timings):
    ranges = []
    index = 0
    for file in sorted(root.glob(f'lane-{suffix}-*.m4s')):
        trun = item(item(item(file.read_bytes(), b'moof'), b'traf'), b'trun')
        count = unpack_u32(trun, 4)
        group = timings[index:index + count]
        assert count and len(group) == count
        ranges.append((min(pts for _, pts, _ in group),
                       max(pts + duration for _, pts, duration in group), index))
        index += count
    assert index == len(timings)
    return ranges


def segment_at(ranges, tick):
    index, = (i for i, (start, end, _) in enumerate(ranges) if start <= tick < end)
    return index


def seek(probe, root, report, ticks, timescale, video, audio, *, error=None, height=480, large_hd_fragments=False):
    mode = '--seek-linear-edits' if height == 480 else f'--seek-linear-edits-{height}p'
    if large_hd_fragments:
        mode += '-512'
    result = subprocess.run([
        probe, mode, root, report,
        *map(str, (ticks, timescale, video, audio)),
    ], capture_output=True, text=True)
    if error:
        assert result.returncode == 1 and result.stderr.strip() == error, result
        for name in ('packets.csv', 'video.sha256', 'audio.s16le'):
            assert (report / name).stat().st_size == 0
        return
    assert result.returncode == 0, result
    return result.stdout.splitlines()


def verify_target(probe, root, output, tick, scale, video_ranges, audio_ranges,
                  baseline, reference, *, height=480, large_hd_fragments=False):
    target = Fraction(tick, scale)
    video_index = segment_at(video_ranges, target * VIDEO_RATE)
    audio_from = math.ceil(target * AUDIO_RATE)
    audio_index = segment_at(audio_ranges, audio_from)
    output.mkdir()
    path = output / 'report'
    report, span = seek(probe, root, path, tick, scale, video_index, audio_index, height=height,
                        large_hd_fragments=large_hd_fragments)
    stats = dict((name, int(value)) for name, value in
                 (pair.split('=') for pair in report.split()))
    assert stats['stale'] == 2 and stats['combined_peak'] <= 12
    end = min(Fraction(video_ranges[-1][1], VIDEO_RATE),
              Fraction(audio_ranges[-1][1], AUDIO_RATE))
    assert span.startswith(f'common={tick}/{scale}..')
    assert Fraction(span.split('..')[1]) == end
    audio_start = audio_ranges[audio_index][0]
    boundary_requests = 2 if audio_index and audio_from < audio_start + 1024 else 0
    assert stats['boundary_requests'] == boundary_requests

    baseline_video, baseline_packets, baseline_pcm = baseline
    independent_video, independent_pcm = reference
    assert video_rows(path / 'video.sha256') == [
        item for item in baseline_video if item[0] >= target * VIDEO_RATE
    ] == [item for item in independent_video if item[0] >= target * VIDEO_RATE]
    actual = packets(path / 'packets.csv')
    clocks = [Fraction(pts, VIDEO_RATE if lane == 'video' else AUDIO_RATE)
              for lane, _, pts, _ in actual]
    assert clocks == sorted(clocks) and clocks[0] >= target
    assert [row for row in actual if row[0] == 'video'] == [
        row for row in baseline_packets if row[0] == 'video' and row[2] >= target * VIDEO_RATE
    ]
    expected_audio = []
    for lane, _, pts, duration in baseline_packets:
        if lane == 'audio' and pts + duration > audio_from:
            first = max(pts, audio_from)
            expected_audio.append(('audio', first, first, pts + duration - first))
    assert [row for row in actual if row[0] == 'audio'] == expected_audio
    first_byte = (audio_from - audio_ranges[0][0]) * 4
    pcm = (path / 'audio.s16le').read_bytes()
    assert pcm == baseline_pcm[first_byte:]
    _, peak = assert_pcm_reference(pcm, independent_pcm[first_byte:])
    print(f'{tick}/{scale}: candidates video={video_index} audio={audio_index}, '
          f'{stats["video"]} images and {len(pcm) // 4} stereo frames, PCM max {peak} LSB, '
          f'{boundary_requests} audio boundary requests, 2 stale generations rejected')


def compare_continuous(probe, root, report, *, audio_units=52, tail=16):
    subprocess.run([probe, '--stream-native-480p-linear-edit', root, report], check=True)
    verify(root, report, short=True, audio_units=audio_units, expected_tail=tail)
    baseline = (video_rows(report / 'video.sha256'), packets(report / 'packets.csv'),
                (report / 'audio.s16le').read_bytes())
    video = lane_bytes(root, '0')
    video_timing, display, yuv = oracle(video, 'video', VIDEO_RATE)
    audio_timing, _, pcm = oracle(lane_bytes(root, 'Tone'), 'audio', AUDIO_RATE,
                                  audio_tail=short_tail_duration(root, tail))
    size = 854 * 480 * 3 // 2
    independent = ([(pts, hashlib.sha256(yuv[i * size:(i + 1) * size]).hexdigest())
                    for i, pts in enumerate(display)],
                   pcm[:sum(duration for _, _, duration in audio_timing) * 4])
    vr = bounds(root, '0', video_timing)
    ar = bounds(root, 'Tone', audio_timing)
    video_packets = json.loads(subprocess.check_output([
        'ffprobe', '-v', 'error', '-show_packets', '-show_entries', 'packet=pts,flags',
        '-of', 'json', 'pipe:0'], input=video))['packets']
    assert [(i, packet['pts']) for i, packet in enumerate(video_packets) if 'K' in packet['flags']] == [
        (i, start) for start, _, i in vr
    ]
    return vr, ar, baseline, independent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('probe', type=Path)
    parser.add_argument('--use-ffmpeg715-fixture', action='store_true')
    args = parser.parse_args()
    probe = args.probe.resolve()
    with tempfile.TemporaryDirectory(prefix='nico-native-edited-seek-') as directory:
        folder = Path(directory)
        root = folder / 'edited-native'
        if args.use_ffmpeg715_fixture:
            archive = Path(__file__).with_name('edited-seek-ffmpeg715.zip')
            assert hashlib.sha256(archive.read_bytes()).hexdigest() == 'fb04061e2d181799a234b754d8f1d17449781775f82d79f73cc22f52241b05b8'
            with ZipFile(archive) as fixtures:
                fixtures.extractall(folder)
        else:
            generate(root, edit_lists=True, pad=False, pns=False)
        vr, ar, baseline, independent = compare_continuous(probe, root, folder / 'continuous')
        assert [interval[0] for interval in vr] == [1014, 9206]
        assert [interval[0] for interval in ar] == [2160, 26736, 50288]

        for tick in range(ar[0][0] - 1, ar[0][0] + 2):
            path = folder / f'before-idr-{tick}'
            seek(probe, root, path, tick, AUDIO_RATE, 0, 0,
                 error='split VOD seek target precedes the candidate IDR')
        path = folder / 'missing-first-preroll'
        seek(probe, root, path, vr[0][0], VIDEO_RATE, 0, 0,
             error='split VOD seek requires a preceding AAC fragment')
        path = folder / 'last-video-gap'
        seek(probe, root, path, vr[1][0] - 1, VIDEO_RATE, 0, 1,
             error='split VOD seek target has no picture in the candidate fragment')
        path = folder / 'wrong-audio-clock'
        seek(probe, root, path, ar[1][0], AUDIO_RATE, 0, 0,
             error='split VOD seek target is outside the candidate AAC fragment')
        print('Rejected audio lead, missing first AU preroll, video gap and wrong audio fragment.')

        targets = [(ar[0][0] + 1024, AUDIO_RATE)]
        targets.extend((start + tick, AUDIO_RATE)
                       for start, _, _ in ar[1:] for tick in (-1, 0, 1))
        targets.extend((vr[1][0] + tick, VIDEO_RATE) for tick in (0, 1))
        for i, (tick, scale) in enumerate(targets):
            verify_target(probe, root, folder / f'seek-{i}', tick, scale,
                          vr, ar, baseline, independent)

        # Put a shortened final AU before the last displayed video frame so
        # that it can be selected directly as a seek target.
        direct = folder / 'edited-direct-tail'
        if not args.use_ffmpeg715_fixture:
            generate(direct, edit_lists=True, pad=False, pns=False, audio_seconds='1.034')
        vr, ar, baseline, independent = compare_continuous(
            probe, direct, folder / 'direct-continuous', audio_units=50, tail=480)
        tail_start = ar[-1][1] - 480
        verify_target(probe, direct, folder / 'direct-tail-seek', tail_start + 1, AUDIO_RATE,
                      vr, ar, baseline, independent)


if __name__ == '__main__':
    main()
