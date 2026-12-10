"""Compare video-only indexed fMP4 output to FFmpeg from the same synthetic file."""
import argparse
import os
from pathlib import Path
import re
import subprocess

from native_hd_soak import describe_input, frame_hashes
from verify_seek import packets, video_rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('probe', type=Path)
    parser.add_argument('fixture', type=Path)
    parser.add_argument('report', type=Path)
    parser.add_argument('--cpu', type=int)
    args = parser.parse_args()
    height, gop, _ = args.fixture.name.split('-')
    video, source = describe_input(args.fixture, int(gop.removesuffix('s')))
    affinity = (lambda: os.sched_setaffinity(0, {args.cpu})) if args.cpu is not None else None
    run = subprocess.run(
        [args.probe.resolve(), f'--indexed-{height}p', args.fixture / 'hls', args.report],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, preexec_fn=affinity)
    print(run.stdout, end='', flush=True)
    assert run.returncode in (0, 1)
    match = re.search(r'indexed_frames=(\d+) .*? max_moof=(\d+) max_au=(\d+) max_read=(\d+)',
                      run.stdout)
    assert match, run.stdout
    decoded, moof, au, max_read = map(int, match.groups())
    assert moof <= 16 * 1024 and au <= 256 * 1024 and max_read <= max(moof, au, 8)
    rows = packets(args.report / 'packets.csv')
    assert decoded == len(rows)
    assert rows == [('video', p['dts'], p['pts'], p['duration']) for p in source[:decoded]]
    pts = sorted(p['pts'] for p in source[:decoded])
    output = video_rows(args.report / 'video.sha256')
    if pts:
        ref_pts = sorted(p['pts'] for p in source)
        stop = ref_pts.index(pts[-1]) + 1
        oracle = dict(zip(ref_pts[:stop], frame_hashes(video, stop), strict=True))
        assert output == [(t, oracle[t]) for t in pts]
    else:
        assert not output
    if run.returncode == 0:
        assert decoded == len(source)
    print(f'{args.fixture.name}: native_exit={run.returncode}, matching {decoded}/{len(source)}'
          ' frames in display order and DTS/PTS in decode order', flush=True)


if __name__ == '__main__':
    main()
