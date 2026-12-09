"""Compare two Windows decoder revisions through the existing 30 fps presentation probe."""

from argparse import ArgumentParser
import hashlib
import json
from pathlib import Path
from subprocess import TimeoutExpired

from windows_presentation import Desktop, play
from windows_presentation_compare import fixture_digest, report


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    parser.add_argument('baseline', type=Path)
    parser.add_argument('candidate', type=Path)
    args = parser.parse_args()
    root = args.root.resolve()
    fixture = root / 'fixture-30'
    master = fixture / 'master.m3u8'
    assert master.is_file(), 'expected the fixture created by the ordinary screen smoke'
    font = root / 'NotoSansCJKjp-Regular.otf'
    hashes = fixture_digest(fixture)
    digest = hashlib.sha256(json.dumps(hashes, sort_keys=True).encode()).hexdigest()
    desktop = Desktop()
    revisions = (('baseline', args.baseline.resolve()), ('candidate', args.candidate.resolve()))
    failed = False
    for trial, order in enumerate((revisions, revisions[::-1]), 1):
        for revision, binary in order:
            folder = root / f'decoder-{revision}-{trial}'
            try:
                result = play(desktop, binary, font, master, folder, 30,
                              software=True, capture_paused_palette=False)
            except (AssertionError, OSError, TimeoutExpired) as err:
                result = dict(fps=30, result='probe-error', detail=str(err))
            if result['result'] == 'complete' and not result['desktop_observed_pictures_lower_bound']:
                result['result'] = 'no-desktop-frames'
            report(dict(revision=revision, pair=trial, fixture_sha256=digest, **result))
            failed |= result['result'] != 'complete'
    assert fixture_digest(fixture) == hashes, 'comparison fixture changed'
    raise SystemExit(int(failed))


if __name__ == '__main__':
    main()
