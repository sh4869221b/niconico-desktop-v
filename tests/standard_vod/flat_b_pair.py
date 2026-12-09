"""Test a native x264 flat B pair and existing 360p playback."""

from argparse import ArgumentParser
from pathlib import Path

from local_headless import check_playback, launch, verify
from x264_local_coverage import ALIGNMENT_ERROR, COMPAT, FPS, MOTION, SCROLL, generate, reject

PAIR = '--flat-b-pair'
PAIR_LIMIT = 'High AVC B supports only one picture between the same anchors'


def play(app, fixture, pcm, *flags):
    result = launch(app, fixture.master, pcm, *flags)
    assert result.returncode == 0, (result.stdout, result.stderr)
    check_playback(pcm, fixture.pictures, fixture.stereo_pcm, FPS)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--base', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    app = args.app.resolve()
    output = args.output.resolve()
    output.mkdir(parents=True)

    pair = generate(output / 'flat-pair', SCROLL, 'fast', 'bframes=2:b-pyramid=none',
                    save_planes=True, picture_count=4)
    if args.base:
        reject(args.base.resolve(), pair, output / 'base-tail.f32le', {PAIR_LIMIT}, COMPAT)
    reject(app, pair, output / 'strict.f32le', {ALIGNMENT_ERROR})
    reject(app, pair, output / 'pair-only.f32le', {ALIGNMENT_ERROR}, PAIR)
    reject(app, pair, output / 'tail-only.f32le', {PAIR_LIMIT}, COMPAT)
    play(app, pair, output / 'pair-and-tail.f32le', COMPAT, PAIR)

    ordinary = generate(output / 'ordinary-b1', MOTION, 'fast',
                        'bframes=1:b-adapt=0:b-pyramid=none', picture_count=8)
    if args.base:
        play(args.base.resolve(), ordinary, output / 'ordinary-base.f32le', COMPAT)
    play(app, ordinary, output / 'ordinary-tail.f32le', COMPAT)
    play(app, ordinary, output / 'ordinary-both.f32le', COMPAT, PAIR)
    verify(app, output / 'strict-25', 25, 64, True)
    verify(app, output / 'strict-30', 30, 48, False)


if __name__ == '__main__':
    main()
