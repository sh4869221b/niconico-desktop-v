"""Compare timestamps and frame hashes for the exact local HD fixture."""

from fractions import Fraction
import re

from ffmpeg_gui_media import SECONDS
from windows_d3d11va import adapter_proof, run
from windows_ffmpeg_hd_manual import MODES, RATE, verify_source

READBACK = 'format=d3d11,hwdownload,format=nv12'
PRESENT = ('trim=start=0.000,setpts=PTS-(0.000)/TB,'
           'scale=640:360:force_original_aspect_ratio=decrease,'
           'pad=640:360:(ow-iw)/2:(oh-ih)/2,setsar=1')
CPU_NV12 = 'scale=iw:ih,format=nv12'


def framehash_args(ffmpeg, adapter, graph, fmt):
    if adapter is None:
        device = ['-hwaccel', 'none']
    else:
        device = ['-noauto_conversion_filters', '-init_hw_device',
                  f'd3d11va=decode:{adapter.ordinal}', '-hwaccel', 'd3d11va',
                  '-hwaccel_device', 'decode', '-hwaccel_output_format', 'd3d11']
    return [ffmpeg, '-nostdin', '-hide_banner', '-loglevel', 'verbose', '-nostats', '-xerror',
            '-copyts', *device, '-threads', '2', '-max_pixels', '8294400', '-i', 'master.m3u8',
            '-map', '0:v:0', '-an', '-sn', '-dn', '-vf', graph, '-filter_threads', '1',
            '-c:v', 'rawvideo', '-pix_fmt', fmt, '-threads:v', '1', '-fps_mode', 'passthrough',
            '-enc_time_base:v', 'filter', '-frames:v', str(SECONDS * RATE + 1),
            '-f', 'framehash', '-hash', 'sha256', 'pipe:1']


def frames_from_hashes(output, size, fmt):
    base = re.findall(r'^#tb 0: (\d+/[1-9]\d*)$', output, re.M)
    if len(base) != 1 or f'#dimensions 0: {size[0]}x{size[1]}' not in output.splitlines():
        raise RuntimeError('Unexpected framehash dimensions or time base.')
    ticks = Fraction(base[0])
    length = size[0] * size[1] * (4 if fmt == 'bgra' else 3)
    if fmt == 'nv12':
        length //= 2
    frames = []
    for line in output.splitlines():
        if not line or line.startswith('#'):
            continue
        row = re.fullmatch(r'\s*0,\s*(-?\d+),\s*(-?\d+),\s*(\d+),\s*(\d+),\s*([0-9a-f]{64})', line)
        if row is None or int(row[4]) != length:
            raise RuntimeError('Unexpected framehash record or payload length.')
        frames.append((int(row[1]) * ticks, int(row[2]) * ticks, int(row[3]) * ticks, row[5]))
    if len(frames) != RATE * SECONDS or any(a[1] >= b[1] for a, b in zip(frames, frames[1:])):
        raise RuntimeError('Framehash count or presentation order differs from the fixture.')
    return frames


def compare_frames(ffmpeg, resolution, root, device):
    size = MODES[resolution]
    verify_source(ffmpeg, root, size)
    profiles = (
        ('cpu_nv12', None, CPU_NV12, 'nv12', size),
        ('gpu_nv12', device, READBACK, 'nv12', size),
        ('cpu_bgra', None, PRESENT, 'bgra', (640, 360)),
        ('cpu_through_nv12_bgra', None, f'{CPU_NV12},{PRESENT},format=bgra', 'bgra', (640, 360)),
        ('gpu_bgra', device, f'{READBACK},{PRESENT},format=bgra', 'bgra', (640, 360)),
    )
    result = {}
    for label, adapter, graph, fmt, dimensions in profiles:
        status, output, trace = run(label, framehash_args(ffmpeg, adapter, graph, fmt), root)
        if status:
            raise RuntimeError(f'{label} could not decode and hash the complete fixture.')
        if adapter is not None:
            adapter_proof(trace, adapter)
        result[label] = frames_from_hashes(output, dimensions, fmt)
    for left, right in (('cpu_nv12', 'gpu_nv12'), ('cpu_bgra', 'cpu_through_nv12_bgra'),
                        ('cpu_through_nv12_bgra', 'gpu_bgra'), ('cpu_bgra', 'gpu_bgra')):
        a, b = result[left], result[right]
        matched = [(x, y) for x, y in zip(a, b) if x[:3] == y[:3]]
        changed = sum(x[3] != y[3] for x, y in matched)
        print(f'oracle source={resolution} pair={left}/{right} decoded={len(a)}/{len(b)} '
              f'timeline_mismatches={len(a)-len(matched)} frames_with_different_hash={changed}/'
              f'{len(matched)}', flush=True)
