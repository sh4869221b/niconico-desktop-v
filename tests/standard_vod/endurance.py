"""Run exact PCM and presentation checks for the 32-second split-VOD UI fixture."""

from argparse import ArgumentParser
import json
from pathlib import Path
import subprocess

import numpy as np

from endurance_fixture import PLAY_SECONDS, RATE, generate
from gui_smoke import TESTS, display, rgba_reference, run_trial
from verify import oracle


def references(streams, fps):
    _, pts, yuv = oracle(streams['video'], 'video', fps)
    assert pts == list(range(2 * fps, (2 + PLAY_SECONDS) * fps))
    rgba = rgba_reference(yuv)
    assert len(rgba) == len(pts)
    del yuv
    _, points, audio = oracle(streams['audio'], 'audio', RATE)
    assert points == list(range(2 * RATE, (2 + PLAY_SECONDS) * RATE, 1024))
    assert len(audio) == PLAY_SECONDS * RATE * 4
    samples = np.frombuffer(audio, dtype='<i2').astype('<f4')
    samples *= 0.75 / 32768
    return [(p * RATE // fps, digest) for p, digest in zip(pts, rgba)], samples.tobytes()


def main():
    parser = ArgumentParser(description=__doc__)
    for key in ('player', 'font', 'output'):
        parser.add_argument('--' + key, type=Path, required=True)
    parser.add_argument('--fps', type=int, choices=(25, 30), action='append')
    parser.add_argument('--normal-runs', type=int, choices=(1, 2, 3), default=2)
    parser.add_argument('--require-complete-images', action='store_true')
    args = parser.parse_args()
    for key in ('player', 'font', 'output'):
        setattr(args, key, getattr(args, key).resolve())
    args.output.mkdir()
    subprocess.run(['gcc', '-O2', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC',
                    '-o', args.output / 'backend.so', TESTS / 'audio_gap/trace_backend.c',
                    '-ldl'], check=True)
    with display(args.output) as name:
        for fps in args.fps or (30, 25):
            fixture = args.output / f'fixture-{fps}'
            refs, pcm = references(generate(fixture, fps), fps)
            plans = [(f'normal-{i + 1}', None) for i in range(args.normal_runs)]
            plans += [('delay-video', f'video{(PLAY_SECONDS * fps // 32) // 2}.m4s'),
                      ('delay-audio', 'audio17.m4s')]
            results = []
            for label, delay in plans:
                results.append(run_trial(args, f'{fps}-{label}', name, fixture, refs, pcm,
                                         delay=delay, independent=True, endurance=True))
            (args.output / f'{fps}-summary.json').write_text(json.dumps(results, indent=2))


if __name__ == '__main__':
    main()
