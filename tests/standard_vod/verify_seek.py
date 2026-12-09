"""Verify a bounded split-VOD seek against continuous V and independent FFmpeg."""
import argparse
import csv
from fractions import Fraction
import hashlib
import math
import os
from pathlib import Path
import struct
import subprocess
import tempfile

from verify import TRACKS, boxes, fragment, generate, oracle, source_samples

VIDEO_RATE = 30
AUDIO_RATE = 48000
AUDIO_ORIGIN = TRACKS['audio'][5]
AUDIO_AU = TRACKS['audio'][6]
PICTURE_BYTES = 640 * 360 * 3 // 2
TARGETS = (
    # Exact video IDR, B PTS, final sample of the selected audio fragment,
    # then half an audio tick before a complete AU in a different audio fragment.
    (98, 30, 1, 1),
    (99, 30, 1, 1),
    (169599, 48000, 1, 1),
    (341247, 96000, 1, 2),
)
BOUNDARY = 169600
BOUNDARY_TARGETS = ((BOUNDARY, 48000, 1, 2), (BOUNDARY + 1, 48000, 1, 2))


def command(probe, root, output, point):
    return [probe, '--seek', root, output, *map(str, point)]


def video_rows(path):
    return [(int(pts), digest) for pts, digest in
            (row.split() for row in path.read_text().splitlines())]


def packets(path):
    with path.open(newline='') as report:
        return [(lane, int(dts), int(pts), int(length)) for lane, dts, pts, length in csv.reader(report)]


def assert_pcm_reference(actual, expected):
    assert len(actual) == len(expected)
    difference = [abs(a[0] - b[0]) for a, b in zip(
        struct.iter_unpack('<h', actual), struct.iter_unpack('<h', expected))]
    assert difference and max(difference) <= 1
    return sum(delta != 0 for delta in difference), max(difference)


def verify_target(probe, root, point, baseline_video, baseline_packets, baseline_pcm, independent,
                  recovery=False):
    suffix = '-recovery' if recovery else ''
    output = root / f'seek-{point[0]}-{point[1]}{suffix}'
    env = dict(os.environ, NICO_TEST_AAC_BOUNDARY_RETRY='1' if recovery else '0')
    result = subprocess.run(command(probe, root, output, point), check=True, capture_output=True,
                            text=True, env=env)
    report, span = result.stdout.splitlines()
    stats = {key: int(value) for key, value in (item.split('=') for item in report.split())}
    ticks, scale, _, audio_index = point
    target = Fraction(ticks, scale)
    audio_from = math.ceil(target * AUDIO_RATE)
    first_pcm_byte = (audio_from - AUDIO_ORIGIN) * 4
    selected_start = AUDIO_ORIGIN + audio_index * TRACKS['audio'][3] * AUDIO_AU
    extra = 2 if audio_index and selected_start <= audio_from < selected_start + AUDIO_AU else 0
    assert span == f'common={ticks}/{scale}..122/30'
    assert stats['stale'] == 1 and stats['blocked'] > 0
    assert stats['video_requests'] == 1 and stats['audio_requests'] == 3 - audio_index + extra
    assert stats['boundary_requests'] == extra and stats['boundary_recovery'] == int(recovery)
    assert stats['retried'] + extra == stats['video_requests'] + stats['audio_requests']
    assert 1 <= stats['held_peak'] <= 12 and 1 <= stats['dpb_peak'] <= 4
    assert stats['combined_peak'] <= 12
    expected_video = [(pts, digest) for pts, digest in baseline_video if Fraction(pts, VIDEO_RATE) >= target]
    assert stats['video'] == len(expected_video)
    assert stats['video'] <= stats['video_decoded'] <= 24
    if target > Fraction(98, VIDEO_RATE):
        assert stats['video_decoded'] > stats['video']
    assert video_rows(output / 'video.sha256') == expected_video

    measured = packets(output / 'packets.csv')
    clock = [Fraction(pts, VIDEO_RATE if lane == 'video' else AUDIO_RATE) for lane, _, pts, _ in measured]
    assert clock == sorted(clock) and clock[0] >= target
    assert [row for row in measured if row[0] == 'video'] == [
        row for row in baseline_packets if row[0] == 'video' and Fraction(row[2], VIDEO_RATE) >= target]
    expected_audio = [('audio', max(pts, audio_from), max(pts, audio_from),
                       min(length, pts + length - audio_from))
                      for lane, _, pts, length in baseline_packets if lane == 'audio' and pts + length > audio_from]
    assert [row for row in measured if row[0] == 'audio'] == expected_audio
    assert all(row[2] + row[3] == following[2] for row, following in zip(expected_audio, expected_audio[1:]))
    assert stats['audio'] == len(expected_audio) and stats['audio_decoded'] == len(expected_audio) + 1
    pcm = (output / 'audio.s16le').read_bytes()
    assert pcm == baseline_pcm[first_pcm_byte:]
    assert len(pcm) == sum(row[3] for row in expected_audio) * 4
    detail = 'exact continuous V PCM'
    if independent:
        ff_video, ff_pcm = independent
        assert expected_video == [(pts, digest) for pts, digest in ff_video if Fraction(pts, VIDEO_RATE) >= target]
        count, maximum = assert_pcm_reference(pcm, ff_pcm[first_pcm_byte:])
        detail += f', FFmpeg {count} components differ, max {maximum} LSB'
    print(f'{ticks}/{scale}: {report} first_audio={audio_from} pcm_frames={len(pcm)//4}; {detail}')


def assert_failure(probe, root, name, point, message, empty=True):
    output = root / name
    result = subprocess.run(command(probe, root, output, point), capture_output=True, text=True)
    assert result.returncode != 0 and message in result.stderr, (name, result.stderr)
    if empty:
        assert (output / 'video.sha256').stat().st_size == 0
        assert (output / 'audio.s16le').stat().st_size == 0
        assert (output / 'packets.csv').stat().st_size == 0
    print(f'reject: {name}')
    return output


def replace_idr(data):
    mutable = bytearray(data)
    mdat, = (lo for kind, lo, _ in boxes(data, 0, len(data)) if kind == b'mdat')
    offset = mdat
    while True:
        size = struct.unpack_from('>I', data, offset)[0]
        offset += 4
        if data[offset] & 31 == 5:
            mutable[offset] = (data[offset] & 0xe0) | 1
            return mutable
        offset += size


def put_pts_before_idr(data):
    mutable = bytearray(data)
    trun = data.index(b'trun') + 4
    first, second = trun + 20, trun + 32
    a, b = struct.unpack_from('>I', data, first)[0], struct.unpack_from('>I', data, second)[0]
    # Exchange absolute PTS while keeping DTS, sizes and sync flags.
    struct.pack_into('>I', mutable, first, b + 1)
    struct.pack_into('>I', mutable, second, a - 1)
    return mutable


def pns_access_unit():
    # Synthetic AAC-LC stereo with a shared long window and PNS codebook 13.
    header = '0010000' + '1' + '0000' + '000001' + '0' + '10'
    channel = '10101010' + '110100001' + '100000000' + '000'
    bits = header + channel + channel + '111'
    bits += '0' * (-len(bits) % 8)
    return int(bits, 2).to_bytes(len(bits) // 8, 'big')


def verify_rejections(probe, root, baseline_pcm):
    assert_failure(probe, root, 'target-before-idr', (97, 30, 1, 1), 'target precedes the candidate IDR')
    assert_failure(probe, root, 'target-after-last-pts', (195, 60, 0, 1), 'no picture in the candidate fragment')
    assert_failure(probe, root, 'no-prior-aac-fragment', (74, 30, 0, 0), 'requires a preceding AAC fragment')

    video = root / 'video1.m4s'
    original_video = video.read_bytes()
    try:
        video.write_bytes(replace_idr(original_video))
        assert_failure(probe, root, 'sync-flag-without-idr', TARGETS[0], 'requires an IDR')
        video.write_bytes(put_pts_before_idr(original_video))
        assert_failure(probe, root, 'pts-before-idr', TARGETS[0], 'requires an IDR')
    finally:
        video.write_bytes(original_video)

    pns = pns_access_unit()
    source, track, _, per_segment, _, first_dts, duration, _, _ = TRACKS['audio']
    units = [sample for i in range(2) for sample in source_samples(source / f'seg{i}.m4s', track, duration)]
    audio_index = 1
    start = audio_index * per_segment
    dts = first_dts + start * duration
    target_sample = math.ceil(Fraction(TARGETS[0][0], TARGETS[0][1]) * AUDIO_RATE)
    target_access_unit = (target_sample - dts) // duration
    audio = root / 'audio1.m4s'
    original_audio = audio.read_bytes()
    try:
        for name, offset in (('pns-in-preroll', -1), ('pns-in-target', 0), ('pns-after-seek', 1)):
            altered = units[start:start + per_segment]
            altered[target_access_unit + offset] = (pns, 0)
            audio.write_bytes(fragment(audio_index + 1, dts, duration, altered, False))
            output = assert_failure(probe, root, name, TARGETS[0], 'cannot restore AAC PNS state',
                                    empty=offset <= 0)
            if offset > 0:
                first = (target_sample - AUDIO_ORIGIN) * 4
                last = (dts + (target_access_unit + offset) * duration - AUDIO_ORIGIN) * 4
                assert (output / 'audio.s16le').read_bytes() == baseline_pcm[first:last]
    finally:
        audio.write_bytes(original_audio)


def verify_cross_boundary_rejections(probe, root):
    point = BOUNDARY_TARGETS[0]
    previous = root / 'audio1.m4s'
    original = previous.read_bytes()
    try:
        previous.unlink()
        assert_failure(probe, root, 'missing-predecessor-resource', point, 'missing seek probe fragment audio1.m4s')
        previous.write_bytes((root / 'audio0.m4s').read_bytes())
        assert_failure(probe, root, 'wrong-predecessor-bytes', point, 'not contiguous with the target')
        altered = bytearray(original)
        struct.pack_into('>I', altered, altered.index(b'tfhd') + 8, 2)
        previous.write_bytes(altered)
        assert_failure(probe, root, 'wrong-predecessor-track', point, 'unknown MP4 fragment track')
        for name, shift in (('gap-before-target', -1), ('overlap-before-target', 1)):
            altered = bytearray(original)
            position = altered.index(b'tfdt') + 8
            first, = struct.unpack_from('>Q', altered, position)
            struct.pack_into('>Q', altered, position, first + shift)
            previous.write_bytes(altered)
            assert_failure(probe, root, name, point, 'not contiguous with the target')

        source, track, _, per_segment, _, first_dts, duration, _, _ = TRACKS['audio']
        units = [x for i in range(2)
                 for x in source_samples(source / f'seg{i}.m4s', track, duration)]
        chunk = units[per_segment:2 * per_segment]
        dts = first_dts + per_segment * duration
        tagged = bytearray(chunk[-1][0])
        assert tagged[0] >> 5 == 1  # Channel-pair element, followed by its four-bit element tag.
        tagged[0] ^= 2
        for name, payload, message in (
            ('pns-in-predecessor', pns_access_unit(), 'cannot restore AAC PNS state'),
            ('changed-tag-before-target', tagged, 'audio tag changed across the boundary'),
        ):
            previous.write_bytes(fragment(2, dts, duration, chunk[:-1] + [(payload, 0)], False))
            assert_failure(probe, root, name, point, message)
    finally:
        previous.write_bytes(original)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('probe', type=Path)
    parser.add_argument('--native-only', action='store_true')
    args = parser.parse_args()
    probe = args.probe.resolve()
    with tempfile.TemporaryDirectory(prefix='nico-split-seek-') as name:
        root = Path(name)
        streams = generate(root)
        output = root / 'continuous'
        subprocess.run([probe, '--stream', root, output], check=True, capture_output=True, text=True)
        baseline_video = video_rows(output / 'video.sha256')
        baseline_packets = packets(output / 'packets.csv')
        baseline_pcm = (output / 'audio.s16le').read_bytes()
        independent = None
        if not args.native_only:
            _, pts, yuv = oracle(streams['video'], 'video', VIDEO_RATE)
            _, _, pcm = oracle(streams['audio'], 'audio', AUDIO_RATE)
            ff_video = [(position, hashlib.sha256(yuv[i * PICTURE_BYTES:(i+1) * PICTURE_BYTES]).hexdigest())
                        for i, position in enumerate(pts)]
            assert baseline_video == ff_video and len(yuv) == len(pts) * PICTURE_BYTES
            assert_pcm_reference(baseline_pcm, pcm)
            independent = ff_video, pcm
        for point in TARGETS + BOUNDARY_TARGETS:
            verify_target(probe, root, point, baseline_video, baseline_packets, baseline_pcm, independent)
        verify_target(probe, root, BOUNDARY_TARGETS[0], baseline_video, baseline_packets,
                      baseline_pcm, independent, recovery=True)
        verify_rejections(probe, root, baseline_pcm)
        verify_cross_boundary_rejections(probe, root)


if __name__ == '__main__':
    main()
