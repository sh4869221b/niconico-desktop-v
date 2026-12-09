"""Check an already-generated AVC B fixture, or a separately labeled playback control."""

from argparse import ArgumentParser
from hashlib import file_digest
import json
from pathlib import Path
import subprocess

import numpy as np

from gui_smoke import BYTES, RATE, rgba_reference
from local_headless import check_playback, launch, verify
from verify import oracle

ORIGINAL_SHA256 = '7f4a6a8d38611aa9af419ea38b441a7736c6a6074085ed4adbe771068cc38692'
FPS = 25
PICTURES = 16


def read_video_packets(data):
    output = subprocess.check_output([
        'ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries',
        'packet=dts,pts,pos,size', '-of', 'json', 'pipe:0',
    ], input=data)
    return [(int(row['dts']), int(row['pts']), data[int(row['pos']):int(row['pos']) + int(row['size'])])
            for row in json.loads(output)['packets']]


def read_lane(root, name):
    lane = root / 'hls' / name
    return (lane / 'initial.mp4').read_bytes() + (lane / 'part-00.m4s').read_bytes()


def exact_references(root):
    path = root / 'native.mp4'
    with path.open('rb') as media:
        original_sha256 = file_digest(media, 'sha256').hexdigest()
    assert original_sha256 == ORIGINAL_SHA256, original_sha256
    original = path.read_bytes()
    video = read_lane(root, 'video')
    native_packets = read_video_packets(original)
    wrapped_packets = read_video_packets(video)
    assert len(native_packets) == len(wrapped_packets) == PICTURES
    dts_shift = wrapped_packets[0][0] - native_packets[0][0]
    pts_shift = wrapped_packets[0][1] - native_packets[0][1]
    assert wrapped_packets == [(dts + dts_shift, pts + pts_shift, data) for dts, pts, data in native_packets]
    _, source_pts, source_pixels = oracle(original, 'video', FPS)
    _, pts, pixels = oracle(video, 'video', FPS)
    assert source_pts == list(range(2, 18))
    assert pts == [at + pts_shift for at in source_pts]
    assert len(pixels) == PICTURES * 640 * 360 * 3 // 2
    assert source_pixels == pixels
    ref = list(zip([at * RATE // FPS for at in pts], rgba_reference(pixels)))

    _, audio_pts, pcm = oracle(read_lane(root, 'audio'), 'audio', RATE)
    count = PICTURES * RATE // FPS
    assert audio_pts == list(range(ref[0][0], ref[0][0] + count, 1024))
    assert len(pcm) == count * 4
    pcm = np.frombuffer(pcm, '<i2').astype('<f4')
    pcm *= 0.75 / 32768
    print(json.dumps(dict(fixture='exact-b16', original_sha256=original_sha256,
                          source_display_pts=source_pts, hls_display_pts_48khz=[at for at, _ in ref])),
          flush=True)
    return ref, pcm.tobytes()


def check_base_prefix(pcm, ref, expected, exit_code):
    assert exit_code == 1, exit_code
    reason = pcm.with_suffix('.f32le.error').read_text(encoding='utf-8').strip()
    assert 'requires exactly two decoded reference anchors' in reason, reason
    trace = pcm.with_suffix('.f32le.trace').read_text(encoding='ascii').splitlines()
    prefix = []
    for line in trace:
        if line.startswith('local frame '):
            _, _, at, end, digest = line.split()
            assert int(end) - int(at) == RATE // FPS
            prefix.append((int(at), digest))
    assert len(prefix) < len(ref) and prefix == ref[:len(prefix)]
    observed = np.frombuffer(pcm.read_bytes(), '<f4')
    assert observed.size % 2 == 0 and observed.nbytes <= len(expected)
    delta = None
    if observed.size:
        reference = np.frombuffer(expected, '<f4', count=observed.size)
        delta = float(np.max(np.abs(observed - reference)) / (0.75 / 32768))
        assert delta <= 1, delta
    print(json.dumps(dict(fixture='exact-b16', implementation='base', matched_prefix=len(prefix),
                          expected_pictures=len(ref), compared_pcm_frames=observed.nbytes // BYTES,
                          expected_pcm_frames=len(expected) // BYTES, max_lsb=delta, reason=reason)),
          flush=True)


def main():
    parser = ArgumentParser(description=__doc__)
    for name in ('base', 'candidate', 'output'):
        parser.add_argument('--' + name, type=Path, required=True)
    parser.add_argument('--fixture', type=Path, help='existing veryfast-16 directory with native.mp4 and hls/')
    args = parser.parse_args()
    args.output.mkdir()
    if args.fixture is None:
        print('exact-b16: blocked (original fixture not supplied)', flush=True)
        for name, player in (('base', args.base), ('candidate', args.candidate)):
            print(f'separate strict I/P positive control: {name}', flush=True)
            verify(player.resolve(), args.output.resolve() / f'control-{name}', FPS, 64, True)
        return

    ref, pcm = exact_references(args.fixture)
    master = (args.fixture / 'hls/master.m3u8').resolve()
    base_pcm = (args.output / 'base.f32le').resolve()
    base = launch(args.base.resolve(), master, base_pcm)
    check_base_prefix(base_pcm, ref, pcm, base.returncode)
    candidate_pcm = (args.output / 'candidate.f32le').resolve()
    candidate = launch(args.candidate.resolve(), master, candidate_pcm)
    assert candidate.returncode == 0, (candidate.stdout, candidate.stderr)
    print('exact-b16: candidate completed', flush=True)
    check_playback(candidate_pcm, ref, pcm, FPS)


if __name__ == '__main__':
    main()
