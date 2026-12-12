"""Compare two optimized split-VOD probes on the same synthetic bytes on Linux."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'standard_vod'))
from verify import generate


def digest(path):
    with path.open('rb') as handle:
        return hashlib.file_digest(handle, 'sha256').hexdigest()


def playback(binary, source, destination, timing):
    start = time.perf_counter()
    with timing.open('w+') as log, subprocess.Popen(
            [binary, '--stream', source, destination], stdout=log, stderr=subprocess.STDOUT) as child:
        _, status, usage = os.wait4(child.pid, 0)
        child.returncode = os.waitstatus_to_exitcode(status)
        wall = time.perf_counter() - start
        if child.returncode:
            log.seek(0)
            raise RuntimeError(f'{binary} exited {child.returncode}: {log.read()}')
    result = {name: digest(destination / name)
              for name in ('packets.csv', 'video.sha256', 'audio.s16le')}
    return {'wall_seconds': wall, 'cpu_seconds': usage.ru_utime + usage.ru_stime,
            'rss_kib': usage.ru_maxrss}, result


def comparison(binaries, output):
    with tempfile.TemporaryDirectory(prefix='nico-v-toolchain-') as temp:
        root = Path(temp)
        source = root / 'fixture'
        source.mkdir()
        generate(source)
        sources = {p.name: digest(p) for p in sorted(source.iterdir()) if p.is_file()}
        common = None
        results = []
        for pair in range(4):
            order = ('reference', 'candidate') if pair % 2 == 0 else ('candidate', 'reference')
            for label in order:
                name = f'{pair}-{label}'
                counters, checksums = playback(binaries[label], source, root / name, root / f'{name}.log')
                if common is None:
                    common = checksums
                assert checksums == common, f'{name}: YUV, DTS/PTS or PCM changed'
                if pair:
                    results.append(dict(pair=pair, compiler=label, **counters))
        summary = {label: {
            metric: {
                'min': min(values),
                'median': statistics.median(values),
                'max': max(values),
            }
            for metric in ('wall_seconds', 'cpu_seconds', 'rss_kib')
            if (values := [row[metric] for row in results if row['compiler'] == label])
        } for label in binaries}
        output.write_text(json.dumps({
            'fixture_sha256': sources,
            'binary_sha256': {label: digest(p) for label, p in binaries.items()},
            'output_sha256': common,
            'samples': results,
            'summary': summary,
        }, indent=2) + '\n')
        print(json.dumps(summary, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for label in ('reference', 'candidate', 'output'):
        parser.add_argument(label, type=Path)
    args = parser.parse_args()
    comparison({'reference': args.reference.resolve(), 'candidate': args.candidate.resolve()},
               args.output.resolve())


if __name__ == '__main__':
    main()
