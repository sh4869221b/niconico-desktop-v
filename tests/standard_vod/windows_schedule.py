"""Pair D3D11 frame-pacing probes using one V 0.5.3 build on one hosted Windows desktop."""

from argparse import ArgumentParser
from hashlib import sha256
import json
from pathlib import Path
import subprocess

from endurance import references
from endurance_fixture import PLAY_SECONDS
from local_headless import check_playback, launch
from windows_presentation import Desktop, generate, play
from windows_presentation_compare import fixture_digest, report


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    args = parser.parse_args()
    root = args.root.resolve()
    font = root / 'NotoSansCJKjp-Regular.otf'
    binary = root / 'NiconicoDesktopV.exe'
    desktop = Desktop()
    failures = []
    for fps in (25, 30):
        fixture = root / f'fixture-{fps}'
        ref, pcm = references(generate(fixture, fps), fps)
        hashes = fixture_digest(fixture)
        digest = sha256(json.dumps(hashes, sort_keys=True).encode()).hexdigest()
        report(dict(fps=fps, fixture_sha256=digest, expected_pictures=PLAY_SECONDS * fps))

        master = fixture / 'master.m3u8'
        actual = root / f'actual-{fps}.f32le'
        result = launch(binary, master, actual)
        assert result.returncode == 0, (result.stdout, result.stderr)
        check_playback(actual, ref, pcm, fps)

        forward = ('baseline', 'present-only')
        if fps == 30:
            forward = forward[::-1]
        for pair, order in enumerate((forward, forward[::-1]), 1):
            for variant in order:
                folder = root / f'{fps}-{pair}-{variant}'
                try:
                    stats = play(desktop, binary, font, master, folder, fps, software=True,
                                 capture_paused_palette=False, schedule=variant)
                    assert stats['result'] == 'complete' and stats['desktop_observed_pictures_lower_bound'] > 0, stats
                    counted = stats['expired_queued_before_deadline'] + stats['expired_queued_after_deadline']
                    assert counted == stats['missed_canvas_pictures'], stats
                except (AssertionError, OSError, subprocess.TimeoutExpired) as err:
                    failures.append((fps, pair, variant))
                    stats = dict(result='probe-error', detail=str(err))
                report(dict(fps=fps, pair=pair, variant=variant, **{k: v for k, v in stats.items() if k != 'fps'}))
        assert fixture_digest(fixture) == hashes, 'comparison material changed during playback'
    assert not failures, failures


if __name__ == '__main__':
    main()
