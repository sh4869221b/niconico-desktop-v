"""Compare four player builds on one local split VOD using Xvfb and paced ALSA."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'standard_vod'))
from local_gui import TESTS, display, fixture, positive


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--font', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('players', type=Path, nargs=4)
    args = parser.parse_args()
    args.output = args.output.resolve()
    args.font = args.font.resolve()
    args.output.mkdir()
    subprocess.run(['gcc', '-O2', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC',
                    '-o', args.output / 'backend.so', TESTS / 'audio_gap' / 'trace_backend.c',
                    '-ldl'], check=True)
    sample = args.output / 'fixture'
    sample.mkdir()
    # 12.8 seconds preserves the existing track/fragment quotas.
    master, video, pcm = fixture(sample, 30, 384, False)
    hashes = {str(path.relative_to(sample)): hashlib.sha256(path.read_bytes()).hexdigest()
              for path in sorted(sample.rglob('*')) if path.is_file()}
    results = []
    labels = ('v052', 'v053', 'v053-nocache', 'v053-nocache-lto')
    players = {label: path.resolve() for label, path in zip(labels, args.players)}
    orders = [labels, labels[::-1], (labels[1], labels[0], labels[3], labels[2]),
              (labels[2], labels[3], labels[0], labels[1])]
    with display(args.output) as screen:
        for number, order in enumerate(orders, start=1):
            for label in order:
                run = SimpleNamespace(player=players[label], font=args.font, output=args.output,
                                      require_complete_images=False)
                result = positive(run, args.output / f'{number}-{label}', screen, master,
                                  video, pcm, click=False, timing_observation=True)
                if results:
                    assert result['media_pcm_sha256'] == results[0]['media_pcm_sha256'], label
                results.append(dict(compiler=label, round=number, **result))
                (args.output / 'comparison.json').write_text(json.dumps({
                    'source_sha256': hashes, 'trials': results,
                }, indent=2) + '\n')


if __name__ == '__main__':
    main()
