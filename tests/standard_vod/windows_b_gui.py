"""Verify the exact short B fixture and a 32-second stream in the Windows GUI."""

from argparse import ArgumentParser
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import subprocess

import numpy as np

from endurance_fixture import continuous_audio
from gui_smoke import RATE, rgba_reference
from local_gui import write_lane
from local_headless import check_playback, launch
from verify import oracle
from windows_b_dependent import FPS, PICTURES, read_lane, read_video_packets, references
from windows_presentation import Desktop, play
from windows_presentation_compare import fixture_digest, report
from x264_local_coverage import MOTION, generate

SECONDS = 32
SHORT_MANIFEST = 'edd2c0a96cc3cc2356fdb5f34de7c0ff690b24c2f709e6260ffb0d763e46520c'


def b_picture_ids(video, expected_count):
    output = subprocess.check_output([
        'ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_frames', '-show_entries',
        'frame=pict_type,pts', '-of', 'json', 'pipe:0',
    ], input=video)
    frames = json.loads(output)['frames']
    assert len(frames) == expected_count
    first = int(frames[0]['pts'])
    assert [int(frame['pts']) for frame in frames] == list(range(first, first + expected_count))
    counts = Counter(frame['pict_type'] for frame in frames)
    selected = {i for i, frame in enumerate(frames, 1) if frame['pict_type'] == 'B'}
    assert selected and counts['I'] == expected_count // PICTURES, counts
    return selected, dict(counts)


def endurance_fixture(short, root):
    root.mkdir()
    master = root / 'master.m3u8'
    master.write_bytes((short / 'hls/master.m3u8').read_bytes())
    old = read_video_packets(read_lane(short, 'video'))
    units = [(au, pts - dts) for dts, pts, au in old]
    assert len(units) == PICTURES
    count = SECONDS * FPS
    video = write_lane(root / 'video/main.m3u8', (short / 'hls/video/initial.mp4').read_bytes(),
                       units * (count // PICTURES), FPS, 1, 2 * PICTURES, old[0][0], False,
                       gop_size=PICTURES)
    first_pts = min(pts for _, pts, _ in old)
    audio = write_lane(root / 'audio/main.m3u8', (short / 'hls/audio/initial.mp4').read_bytes(),
                       [(au, 0) for au in continuous_audio()], RATE, 1024, 45,
                       first_pts * RATE // FPS, False)
    wrapped = read_video_packets(video)
    assert wrapped == [(dts + gop * PICTURES, pts + gop * PICTURES, au)
                       for gop in range(count // PICTURES) for dts, pts, au in old]
    _, points, yuv = oracle(video, 'video', FPS)
    assert points == list(range(first_pts, first_pts + count))
    ref = list(zip([at * RATE // FPS for at in points], rgba_reference(yuv), strict=True))
    _, audio_pts, pcm = oracle(audio, 'audio', RATE)
    assert audio_pts == list(range(ref[0][0], ref[0][0] + SECONDS * RATE, 1024))
    assert len(pcm) == SECONDS * RATE * 4
    expected = np.frombuffer(pcm, '<i2').astype('<f4')
    expected *= 0.75 / 32768
    return video, ref, expected.tobytes()


def exercise(label, desktop, app, font, fixture, root, video, ref, pcm):
    master = fixture / 'master.m3u8'
    hashes = fixture_digest(fixture)
    selected, picture_types = b_picture_ids(video, len(ref))
    report(dict(fixture=label, picture_types=picture_types, file_count=len(hashes),
                fixture_sha256=sha256(json.dumps(hashes, sort_keys=True).encode()).hexdigest()))
    report(dict(fixture=label, check='headless-ffmpeg-reference'))
    actual = root / f'{label}.f32le'
    result = launch(app, master, actual)
    assert result.returncode == 0, (result.stdout, result.stderr)
    check_playback(actual, ref, pcm, FPS)

    trials = 2 if label == 'short' else 1
    verified_display = False
    for n in range(1, trials + 1):
        try:
            result = play(desktop, app, font, master, root / f'{label}-{n}', FPS, software=True,
                          capture_paused_palette=False, picture_count=len(ref),
                          exercise_pause=label == '32s', selected_ids=selected)
        except (AssertionError, OSError, subprocess.TimeoutExpired) as error:
            result = dict(result='probe-error', detail=str(error))
        report(dict(fixture=label, trial=n, **result))
        verified_display |= (result['result'] == 'complete'
                             and result['selected_desktop_lower_bound'] > 0
                             and result['selected_video_sample'] is not None)
    assert fixture_digest(fixture) == hashes, 'fixture changed during playback'
    return verified_display


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    args = parser.parse_args()
    root = args.root.resolve()
    app = root / 'NiconicoDesktopV.exe'
    font = root / 'NotoSansCJKjp-Regular.otf'
    desktop = Desktop()

    short = root / 'veryfast-16'
    generate(short, MOTION, 'veryfast', '')
    for playlist in (short / 'hls').rglob('*.m3u8'):
        playlist.write_bytes(playlist.read_text(encoding='ascii').encode('ascii'))
    ref, pcm, fingerprints = references(short, require_original=True)
    manifest = sha256(json.dumps(fingerprints, sort_keys=True).encode()).hexdigest()
    assert manifest == SHORT_MANIFEST, manifest
    report(dict(fixture='short', original_comparison='12 matching fingerprints', fingerprint_sha256=manifest))
    short_display = exercise('short', desktop, app, font, short / 'hls', root,
                             read_lane(short, 'video'), ref, pcm)

    try:
        result = play(desktop, app, font, short / 'hls/master.m3u8', root / 'wasapi', FPS,
                      software=False, picture_count=PICTURES, exercise_pause=False)
    except (AssertionError, OSError, subprocess.TimeoutExpired) as error:
        result = dict(result='probe-error', detail=str(error))
    report(dict(fixture='short', probe='WASAPI', **result))

    long = root / 'long-hls'
    video, ref, pcm = endurance_fixture(short, long)
    long_display = exercise('32s', desktop, app, font, long, root, video, ref, pcm)
    assert short_display and long_display, (short_display, long_display)


if __name__ == '__main__':
    main()
