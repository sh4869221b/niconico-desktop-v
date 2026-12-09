"""Compare two exact Windows builds on the normal 32-second D3D11 workload."""

from argparse import ArgumentParser
from collections import Counter
import hashlib
import json
from pathlib import Path
import subprocess

from endurance_fixture import PLAY_SECONDS
from verify import SOURCES
from windows_presentation import Desktop, Trace, generate, play
from windows_presentation_compare import fixture_digest, report

BASE = 'f43795d1ac5be5f86e5ee396b4f9dd2423404537'
CURRENT = 'cf8dc59b0f12b98dad72c03cbc41a871c4bd705e'


def stage_summary(folder):
    trace = Trace(folder / 'frames.tsv')
    trace.poll()
    opened = int(trace.last('opened')[0])
    software_clock = int(trace.last('software_clock')[0])
    first_canvas = int(trace.events['commit'][0][4])
    finished = int(trace.last('stage')[2])
    return {
        'open_to_clock_ms': (software_clock - opened) / 1e6,
        'open_to_first_canvas_ms': (first_canvas - opened) / 1e6,
        'open_to_complete_ms': (finished - opened) / 1e6,
        'stage_transitions': len(trace.events['stage']),
    }


def prepare_fixture(folder, fps, repo):
    streams = generate(folder, fps)
    files = fixture_digest(folder)
    video = streams['video']
    ffprobe = subprocess.check_output([
        'ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_frames',
        '-show_entries', 'frame=pict_type', '-of', 'json', 'pipe:0',
    ], input=video)
    pictures = Counter(frame['pict_type'] for frame in json.loads(ffprobe)['frames'])
    gops = PLAY_SECONDS * fps // 32
    assert pictures == {'I': gops, 'P': 31 * gops}, pictures
    source_paths = [SOURCES / 'fourref/48000/init.mp4', SOURCES / 'fourref/48000/seg0.m4s',
                    SOURCES / '48000/init.mp4']
    report({
        'fps': fps,
        'expected_pictures': PLAY_SECONDS * fps,
        'fixture_sha256': hashlib.sha256(json.dumps(files, sort_keys=True).encode()).hexdigest(),
        'fixture_files': len(files),
        'generated_track_sha256': {lane: hashlib.sha256(data).hexdigest() for lane, data in streams.items()},
        'source_sha256': {path.relative_to(repo).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest()
                          for path in source_paths},
        'picture_types': dict(pictures),
        'audio_generator': '32-second stereo sine tones at 443/659 Hz, deterministic, no random seed',
    })
    return files


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    args = parser.parse_args()
    root = args.root.resolve()
    repo = Path(__file__).resolve().parents[2]
    font = root / 'NotoSansCJKjp-Regular.otf'
    desktop = Desktop()
    revisions = {'base': BASE, 'current': CURRENT}
    failed = False
    # Two balanced pairs at 30 fps, followed by a single 25 fps control pair.
    for fps, pairs in ((30, (('base', 'current'), ('current', 'base'))),
                       (25, (('base', 'current'),))):
        fixture = root / f'fixture-{fps}'
        files = prepare_fixture(fixture, fps, repo)
        for pair, order in enumerate(pairs, 1):
            for position, variant in enumerate(order, 1):
                folder = root / f'{fps}-{pair}-{variant}'
                try:
                    result = play(desktop, root / f'{variant}.exe', font, fixture / 'master.m3u8',
                                  folder, fps, software=True, capture_paused_palette=False)
                    if result['result'] == 'complete':
                        result.update(stage_summary(folder))
                        if result['desktop_observed_pictures_lower_bound'] == 0:
                            result['result'] = 'no-desktop-frames'
                except (AssertionError, OSError, subprocess.TimeoutExpired) as err:
                    result = dict(fps=fps, result='probe-error', detail=str(err))
                report(dict(pair=pair, position=position, variant=variant, source_sha=revisions[variant],
                            **result))
                failed |= result['result'] != 'complete'
        assert fixture_digest(fixture) == files, 'fixture changed during the paired trials'
    raise SystemExit(int(failed))


if __name__ == '__main__':
    main()
