"""Check an already-generated AVC B fixture, or a separately labeled playback control."""

from argparse import ArgumentParser
from hashlib import file_digest, sha256
import json
from pathlib import Path
import subprocess

import numpy as np

from gui_smoke import BYTES, RATE, rgba_reference
from local_headless import check_playback, launch, verify
from verify import oracle
from x264_local_coverage import MOTION, generate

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


def digest(data):
    return sha256(data).hexdigest()


def packet_csv(packets):
    return 'dts,pts,duration\n' + ''.join(f'{dts},{pts},{duration}\n' for dts, pts, duration in packets)


def references(root, *, require_original):
    fingerprints = {}
    for path in [root / 'native.mp4', *sorted((root / 'hls').rglob('*'))]:
        if path.is_file():
            with path.open('rb') as media:
                fingerprints[path.relative_to(root).as_posix()] = file_digest(media, 'sha256').hexdigest()
    path = root / 'native.mp4'
    original_sha256 = fingerprints['native.mp4']
    if require_original:
        assert original_sha256 == ORIGINAL_SHA256, original_sha256
    original = path.read_bytes()
    video = read_lane(root, 'video')
    native_packets = read_video_packets(original)
    wrapped_packets = read_video_packets(video)
    assert len(native_packets) == len(wrapped_packets) == PICTURES
    dts_shift = wrapped_packets[0][0] - native_packets[0][0]
    pts_shift = wrapped_packets[0][1] - native_packets[0][1]
    assert wrapped_packets == [(dts + dts_shift, pts + pts_shift, data) for dts, pts, data in native_packets]
    source_timing, source_pts, source_pixels = oracle(original, 'video', FPS)
    timing, pts, pixels = oracle(video, 'video', FPS)
    assert source_pts == list(range(2, 18))
    assert pts == [at + pts_shift for at in source_pts]
    assert len(pixels) == PICTURES * 640 * 360 * 3 // 2
    assert source_pixels == pixels
    rgba = rgba_reference(pixels)
    ref = list(zip([at * RATE // FPS for at in pts], rgba))
    coded = subprocess.check_output([
        'ffmpeg', '-nostdin', '-v', 'error', '-xerror', '-threads', '1',
        '-apply_cropping', '0', '-i', path, '-an', '-pix_fmt', 'yuv420p',
        '-fps_mode', 'passthrough', '-f', 'rawvideo', 'pipe:1',
    ])
    visible_size, coded_size = 640 * 360 * 3 // 2, 640 * 368 * 3 // 2
    assert len(coded) == PICTURES * coded_size
    display = 'native_pts,hls_pts,yuv420p_640x360_sha256,yuv420p_640x368_sha256,app_rgba_sha256\n'
    for i, (source_at, at, rgba_hash) in enumerate(zip(source_pts, pts, rgba, strict=True)):
        yuv_hash = digest(pixels[i * visible_size:(i + 1) * visible_size])
        coded_hash = digest(coded[i * coded_size:(i + 1) * coded_size])
        display += f'{source_at},{at},{yuv_hash},{coded_hash},{rgba_hash}\n'

    _, audio_pts, pcm = oracle(read_lane(root, 'audio'), 'audio', RATE)
    count = PICTURES * RATE // FPS
    assert audio_pts == list(range(ref[0][0], ref[0][0] + count, 1024))
    assert len(pcm) == count * 4
    fingerprints.update({
        'oracle/native-packets.csv': digest(packet_csv(source_timing).encode('ascii')),
        'oracle/hls-video-packets.csv': digest(packet_csv(timing).encode('ascii')),
        'oracle/video-display.csv': digest(display.encode('ascii')),
        'oracle/hls-audio.s16le': digest(pcm),
    })
    if not require_original:
        print(json.dumps(dict(regenerated_hashes=fingerprints), sort_keys=True), flush=True)
    pcm = np.frombuffer(pcm, '<i2').astype('<f4')
    pcm *= 0.75 / 32768
    print(json.dumps(dict(original_mp4_match=original_sha256 == ORIGINAL_SHA256,
                          source_display_pts=source_pts, hls_display_pts_48khz=[at for at, _ in ref])),
          flush=True)
    return ref, pcm.tobytes(), fingerprints


def check_base_prefix(pcm, ref, expected, exit_code, label):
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
    print(json.dumps(dict(fixture=label, implementation='base', matched_prefix=len(prefix),
                          expected_pictures=len(ref), compared_pcm_frames=observed.nbytes // BYTES,
                          expected_pcm_frames=len(expected) // BYTES, max_lsb=delta, reason=reason)),
          flush=True)


def main():
    parser = ArgumentParser(description=__doc__)
    for name in ('base', 'candidate', 'output'):
        parser.add_argument('--' + name, type=Path, required=True)
    source = parser.add_mutually_exclusive_group()
    source.add_argument('--fixture', type=Path, help='existing veryfast-16 directory with native.mp4 and hls/')
    source.add_argument('--regenerate', action='store_true', help='generate a fresh fixture using the pinned tools')
    args = parser.parse_args()
    args.output.mkdir()
    if args.fixture is None and not args.regenerate:
        print('exact-b16: blocked (original fixture not supplied)', flush=True)
        for name, player in (('base', args.base), ('candidate', args.candidate)):
            print(f'separate strict I/P positive control: {name}', flush=True)
            verify(player.resolve(), args.output.resolve() / f'control-{name}', FPS, 64, True)
        return

    fixture = args.fixture
    label = 'exact-b16'
    if args.regenerate:
        fixture = (args.output / 'regenerated-b16').resolve()
        generate(fixture, MOTION, 'veryfast', '')
        # Match the public recipe's Linux playlist serialization on Windows.
        for playlist in (fixture / 'hls').rglob('*.m3u8'):
            playlist.write_bytes(playlist.read_text(encoding='ascii').encode('ascii'))
        label = 'regenerated-b16'
    ref, pcm, _ = references(fixture, require_original=not args.regenerate)
    master = (fixture / 'hls/master.m3u8').resolve()
    base_pcm = (args.output / 'base.f32le').resolve()
    base = launch(args.base.resolve(), master, base_pcm)
    check_base_prefix(base_pcm, ref, pcm, base.returncode, label)
    candidate_pcm = (args.output / 'candidate.f32le').resolve()
    candidate = launch(args.candidate.resolve(), master, candidate_pcm)
    assert candidate.returncode == 0, (candidate.stdout, candidate.stderr)
    print(f'{label}: candidate completed', flush=True)
    check_playback(candidate_pcm, ref, pcm, FPS)


if __name__ == '__main__':
    main()
