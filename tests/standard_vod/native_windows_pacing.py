"""Run the two Windows diagnostic binaries against one verified fixture set."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess

from native_aac_tail import lane_bytes
from native_av_pacing import AUDIO_SCALE, compare_run
from native_hd_soak import describe_input, frame_hashes
from verify import oracle


def verify_inputs(fixtures):
    manifest = Path(__file__).with_name('pacing-fixtures-ffmpeg715.sha256')
    rows = manifest.read_text().splitlines()
    for row in rows:
        expected, relative = row.split('  ', 1)
        assert sha256((fixtures / relative).read_bytes()).hexdigest() == expected, relative
    canonical = ('\n'.join(rows) + '\n').encode('ascii')
    print(f'Original fixture manifest SHA-256 {sha256(canonical).hexdigest()}', flush=True)


def pair(probe):
    info = subprocess.check_output([probe, '--pace-cpu-pair'], text=True).strip()
    match = re.fullmatch(r'video_cpu=(\d+) audio_cpu=(\d+) guest_distinct_cores=1', info)
    assert match and match[1] != match[2], info
    return match[1], match[2]


def run(probes, fixtures, results, cpus, gop, slots, variant, rep, audit=False):
    tag = f'{gop}-{slots}-{variant}-{rep}'
    directory = results / tag
    mode = '--paced-720p-audit' if audit else '--paced-720p'
    print(f'{tag} started', flush=True)
    with directory.with_suffix('.log').open('w') as log:
        proc = subprocess.run([
            probes[variant], mode, fixtures / f'720-{gop}s-motion' / 'hls', directory,
            str(slots), *cpus,
        ], stdout=log, stderr=subprocess.STDOUT, timeout=120)
    print(directory.with_suffix('.log').read_text(), end='', flush=True)
    proc.check_returncode()
    return directory


def compare(fixtures, gop, timed, audits, expected_cpus):
    fixture = fixtures / f'720-{gop}s-motion'
    video, packets = describe_input(fixture, gop)
    frames = sorted(((p['dts'], p['pts'], p['duration']) for p in packets), key=lambda row: row[1])
    hashes = frame_hashes(video, len(frames))
    audio = lane_bytes(fixture / 'hls', 'Tone')
    audio_ref, _, pcm = oracle(audio, 'audio', AUDIO_SCALE)
    for name in ('video.sha256', 'audio.s16le'):
        assert (audits[0] / name).read_bytes() == (audits[1] / name).read_bytes()
    rows = [compare_run(path, frames, audio_ref, hashes, pcm) for path in [*timed, *audits]]
    assert all((row['video_cpu'], row['audio_cpu']) == expected_cpus for row in rows)
    assert all(row['oracle_pixels'] == 720 and row['oracle_pcm_max_lsb'] <= 1 for row in rows[-2:])
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('cached', 'nocache', 'fixtures', 'results'):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    fixtures, results = args.fixtures.resolve(), args.results.resolve()
    probes = {mode: getattr(args, mode).resolve() for mode in ('cached', 'nocache')}
    results.mkdir(parents=True)
    verify_inputs(fixtures)
    cpus = pair(probes['cached'])
    assert cpus == pair(probes['nocache'])
    print(f'Confirmed guest-visible separate cores: AVC logical {cpus[0]}, AAC logical {cpus[1]}', flush=True)
    configurations = [(2, 8), (4, 12), (4, 8), (2, 12)]
    timed = {2: [], 4: []}
    for rep, cases in (('a', configurations), ('b', configurations[::-1])):
        modes = ('cached', 'nocache') if rep == 'a' else ('nocache', 'cached')
        for gop, slots in cases:
            for variant in modes:
                timed[gop].append(run(probes, fixtures, results, cpus, gop, slots, variant, rep))
    for gop in (2, 4):
        audits = [run(probes, fixtures, results, cpus, gop, 8, variant, 'audit', True)
                  for variant in ('cached', 'nocache')]
        summary = compare(fixtures, gop, timed[gop], audits, tuple(map(int, cpus)))
        (results / f'summary-{gop}s.json').write_text(json.dumps(summary, indent=2) + '\n')
        for row in summary:
            print('run_summary=' + json.dumps(row), flush=True)


if __name__ == '__main__':
    main()
