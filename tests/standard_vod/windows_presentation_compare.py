"""Run compiler A/B trials through the fixed Windows D3D11 presentation probe."""

from argparse import ArgumentParser
import hashlib
import json
from pathlib import Path
from subprocess import TimeoutExpired

from windows_presentation import Desktop, generate, play, probe_window

VERSIONS = ('0.5.2', '0.5.3')


def report(row):
    print(json.dumps(row, ensure_ascii=True), flush=True)


def fixture_digest(folder):
    return {str(path.relative_to(folder)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted(folder.rglob('*')) if path.is_file()}


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path, help='Directory with both release binaries and the pinned font')
    root = parser.parse_args().root.resolve()
    font = root / 'NotoSansCJKjp-Regular.otf'
    binaries = {version: root / version / 'NiconicoDesktopV.exe' for version in VERSIONS}
    desktop = Desktop()
    failed = False
    available = {}
    for version, binary in binaries.items():
        if not binary.is_file():
            report(dict(version=version, result='build-unavailable'))
            failed = True
            continue
        window = probe_window(desktop, binary, font, root)
        report(dict(version=version, **window))
        if not window['ordinary_window_found'] or window['exit_code'] != 0:
            failed = True
            continue
        available[version] = binary

    for fps in (25, 30):
        fixture = root / f'fixture-{fps}'
        generate(fixture, fps)
        files = fixture_digest(fixture)
        digest = hashlib.sha256(json.dumps(files, sort_keys=True).encode()).hexdigest()
        report(dict(fps=fps, fixture_sha256=digest, files=len(files)))
        master = fixture / 'master.m3u8'
        for index in range(3):
            order = VERSIONS if (fps == 25) == (index % 2 == 0) else VERSIONS[::-1]
            for version in order:
                if version not in available:
                    continue
                folder = root / f'trial-{fps}-{index + 1}-{version}'
                try:
                    result = play(desktop, available[version], font, master, folder, fps, software=True)
                except (AssertionError, OSError, TimeoutExpired) as err:
                    result = dict(fps=fps, result='probe-error', detail=str(err))
                report(dict(version=version, trial=index + 1, fixture_sha256=digest, **result))
                failed |= result['result'] != 'complete'
        assert fixture_digest(fixture) == files, 'comparison material changed during playback'

    master = root / 'fixture-25' / 'master.m3u8'
    for version, binary in available.items():
        try:
            result = play(desktop, binary, font, master, root / f'wasapi-{version}', 25, software=False)
        except (AssertionError, OSError, TimeoutExpired) as err:
            result = dict(result='probe-error', detail=str(err))
        report(dict(version=version, probe='WASAPI', **result))

    raise SystemExit(int(failed))


if __name__ == '__main__':
    main()
