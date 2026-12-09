"""Compare canonical 360p fixtures through the strict local player."""

from argparse import ArgumentParser
import os
from pathlib import Path

from local_headless import check_playback, launch, verify
from x264_local_coverage import FPS, MOTION, generate, reject

ANCHOR_LIMIT = 'High AVC B picture requires exactly two decoded reference anchors'


def play(app, fixture, pcm):
    result = launch(app, fixture.master, pcm)
    assert result.returncode == 0, (result.stdout, result.stderr)
    check_playback(pcm, fixture.pictures, fixture.stereo_pcm, FPS)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--base', type=Path, help='comparison app at 6dd4967')
    parser.add_argument('--x264-lib', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    app = args.app.resolve()
    output = args.output.resolve()
    output.mkdir(parents=True)
    encoder_env = {**os.environ, 'LD_LIBRARY_PATH': str(args.x264_lib.resolve())}

    short = generate(output / 'veryfast-6', MOTION, 'veryfast', '', save_planes=True,
                     picture_count=6, encoder_env=encoder_env)
    long = generate(output / 'veryfast-16', MOTION, 'veryfast', '', save_planes=True,
                    encoder_env=encoder_env)
    if args.base:
        base = args.base.resolve()
        play(base, short, output / 'base-short.f32le')
        reject(base, long, output / 'base-long.f32le', {ANCHOR_LIMIT})
    play(app, short, output / 'candidate-short.f32le')
    play(app, long, output / 'candidate-long.f32le')

    verify(app, output / 'existing-25', 25, 64, True)
    verify(app, output / 'existing-30', 30, 48, False)


if __name__ == '__main__':
    main()
