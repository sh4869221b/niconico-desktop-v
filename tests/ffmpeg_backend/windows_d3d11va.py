"""Prove D3D11VA surfaces with a local synthetic fixture and installed FFmpeg 7.1.5."""

import argparse
import ctypes as c
from dataclasses import dataclass
from fractions import Fraction
import hashlib
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile
from threading import Thread
from uuid import UUID


WIDTH, HEIGHT, FRAMES = 640, 360, 24
NV12_BYTES = WIDTH * HEIGHT * 3 // 2
OUTPUT_LIMIT = 128 * 1024


@dataclass(frozen=True)
class Adapter:
    ordinal: int
    vendor: int
    device: int
    luid: int
    software: bool


def adapters():
    class Desc(c.Structure):
        _fields_ = [('description', c.c_wchar * 128), ('vendor', c.c_uint32),
                    ('device', c.c_uint32), ('subsystem', c.c_uint32),
                    ('revision', c.c_uint32), ('memory', c.c_size_t * 3),
                    ('luid_low', c.c_uint32), ('luid_high', c.c_uint32),
                    ('flags', c.c_uint32)]

    def iid(text):
        return (c.c_ubyte * 16).from_buffer_copy(UUID(text).bytes_le)

    def call(obj, slot, result, args, *values):
        table = c.cast(obj, c.POINTER(c.POINTER(c.c_void_p))).contents
        return c.WINFUNCTYPE(result, c.c_void_p, *args)(table[slot])(obj, *values)

    def check(error):
        if error < 0:
            raise RuntimeError(f'DXGI failed (0x{error & 0xffffffff:08x}).')

    def release(obj):
        call(obj, 2, c.c_uint32, ())

    pointer = c.POINTER(c.c_void_p)
    factory_iid = iid('50c83a1c-e072-4c48-87b0-3630fa36a6d0')
    adapter_iid = iid('29038f61-3839-4626-91fd-086879011a05')
    factory = c.c_void_p()
    create = c.WinDLL('dxgi.dll').CreateDXGIFactory1
    create.argtypes = [c.c_void_p, pointer]
    create.restype = c.c_int32
    check(create(factory_iid, c.byref(factory)))
    found = []
    try:
        for ordinal in range(33):
            base = c.c_void_p()
            status = call(factory, 7, c.c_int32, (c.c_uint32, pointer), ordinal, c.byref(base))
            if status & 0xffffffff == 0x887a0002:  # DXGI_ERROR_NOT_FOUND
                return found
            check(status)
            try:
                if ordinal == 32:
                    raise RuntimeError('DXGI adapter inventory exceeds the diagnostic limit.')
                adapter = c.c_void_p()
                check(call(base, 0, c.c_int32, (c.c_void_p, pointer), adapter_iid, c.byref(adapter)))
                try:
                    desc = Desc()
                    check(call(adapter, 10, c.c_int32, (c.POINTER(Desc),), c.byref(desc)))
                    luid = (desc.luid_high << 32) | desc.luid_low
                    found.append(Adapter(ordinal, desc.vendor, desc.device, luid, bool(desc.flags & 2)))
                finally:
                    release(adapter)
            finally:
                release(base)
    finally:
        release(factory)


def select_adapter(inventory, ordinal):
    chosen = next((item for item in inventory if item.ordinal == ordinal), None)
    if chosen is None or chosen.software:
        raise RuntimeError('The selected ordinal has no hardware DXGI adapter.')
    if sum((item.vendor, item.device) == (chosen.vendor, chosen.device)
           for item in inventory) != 1:
        raise RuntimeError('The FFmpeg device report cannot distinguish identical PCI IDs.')
    return chosen


def run(stage, command, cwd):
    buffers = [bytearray(), bytearray()]
    env = dict(os.environ)
    env.pop('FFREPORT', None)
    process = subprocess.Popen(command, cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def drain(source, output):
        while data := source.read(4096):
            if len(output) + len(data) > OUTPUT_LIMIT:
                output.extend(data[:OUTPUT_LIMIT + 1 - len(output)])
                process.kill()
                return
            output.extend(data)

    with process:
        workers = [Thread(target=drain, args=(stream, output))
                   for stream, output in zip((process.stdout, process.stderr), buffers)]
        for worker in workers:
            worker.start()
        try:
            process.wait(timeout=20)
        except subprocess.TimeoutExpired:
            raise RuntimeError(f'{stage} timed out.') from None
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
            for worker in workers:
                worker.join()
    if any(len(buf) > OUTPUT_LIMIT for buf in buffers):
        raise RuntimeError(f'{stage} exceeded the diagnostic output limit.')
    return process.returncode, *(buf.decode('utf-8', 'replace') for buf in buffers)


def pair_version(ffmpeg, cwd):
    identities = []
    for name in ('ffmpeg', 'ffprobe'):
        exe = ffmpeg.with_name(name + '.exe')
        status, output, _ = run(name + ' version check', [exe, '-version'], cwd)
        match = re.match(rf'{name} version (n?7\.1\.5(?:[-+][^\s]+)?)\s', output)
        settings = [line for line in output.splitlines() if line.startswith('configuration:')]
        if status or match is None or len(settings) != 1:
            raise RuntimeError('Select a compatible Windows FFmpeg/ffprobe 7.1.5 pair.')
        identities.append((match[1], settings[0]))
    if identities[0] != identities[1]:
        raise RuntimeError('FFmpeg and its sibling ffprobe report different builds.')
    return identities[0][0]


def fixture(ffmpeg, cwd):
    status, _, _ = run('Synthetic fixture generation',
                       [ffmpeg, '-nostdin', '-v', 'error', '-f', 'lavfi',
                        '-i', f'testsrc2=s={WIDTH}x{HEIGHT}:r=24:d=1',
                        '-an', '-c:v', 'libx264', '-threads', '1', '-pix_fmt', 'yuv420p',
                        '-bf', '2', '-g', '12', '-fs', str(4 * 1024 * 1024),
                        '-movflags', '+frag_keyframe+empty_moov+default_base_moof',
                        'synthetic.mp4'], cwd)
    if status:
        raise RuntimeError('Synthetic fixture generation requires libx264 in the installed pair.')


def decode_args(ffmpeg, adapter=None, *, hardware_graph=False):
    if adapter is None:
        device = ['-hwaccel', 'none']
    else:
        device = ['-init_hw_device', f'd3d11va=decode:{adapter.ordinal}',
                  '-hwaccel', 'd3d11va', '-hwaccel_device', 'decode',
                  '-hwaccel_output_format', 'd3d11']
    graph = ('format=d3d11,hwdownload,format=nv12' if hardware_graph
             else 'scale=iw:ih,format=nv12')
    return [ffmpeg, '-nostdin', '-hide_banner', '-loglevel', 'verbose', '-xerror',
            '-noauto_conversion_filters', '-filter_threads', '1', *device,
            '-threads', '1', '-max_pixels', '245760', '-protocol_whitelist', 'file',
            '-f', 'mov', '-i', 'synthetic.mp4', '-map', '0:v:0', '-an', '-sn', '-dn',
            '-vf', graph, '-fps_mode', 'passthrough', '-enc_time_base:v', 'filter',
            '-frames:v', str(FRAMES + 1), '-c:v', 'rawvideo', '-pix_fmt', 'nv12',
            '-threads:v', '1', '-f', 'framehash', '-hash', 'sha256', 'pipe:1']


def frame_hashes(output):
    time_base = re.findall(r'^#tb 0: (\d+/[1-9]\d*)$', output, re.M)
    if (len(time_base) != 1 or '#hash: SHA256' not in output.splitlines()
            or f'#dimensions 0: {WIDTH}x{HEIGHT}' not in output.splitlines()):
        raise RuntimeError('Unexpected framehash format or frame dimensions.')
    clock = Fraction(time_base[0])
    frames = []
    for line in output.splitlines():
        if line.startswith('#') or not line.strip():
            continue
        row = re.fullmatch(r'\s*0,\s*(-?\d+),\s*(-?\d+),\s*(\d+),\s*(\d+),\s*([0-9a-f]{64})', line)
        if row is None or int(row[4]) != NV12_BYTES:
            raise RuntimeError('Unexpected NV12 packet size or framehash row.')
        frames.append((int(row[1]) * clock, int(row[2]) * clock, int(row[3]) * clock, row[5]))
    if len(frames) != FRAMES or any(a[1] >= b[1] for a, b in zip(frames, frames[1:])):
        raise RuntimeError('Unexpected decoded frame count or PTS order.')
    return frames


def adapter_proof(log, chosen):
    prefix = r'\[AVHWDeviceContext @ ([0-9a-fx]+)\] '
    ordinals = re.findall(prefix + r'Selecting d3d11va adapter (\d+)\s*$', log, re.M | re.I)
    devices = re.findall(prefix + r'Using device ([0-9a-f]+):([0-9a-f]+) \(', log, re.I)
    if (len(ordinals) != 1 or ordinals[0][1] != str(chosen.ordinal)
            or devices != [(ordinals[0][0], f'{chosen.vendor:04x}', f'{chosen.device:04x}')]):
        raise RuntimeError('FFmpeg did not uniquely confirm the selected DXGI adapter.')


def verify(ffmpeg, cwd, chosen):
    fixture(ffmpeg, cwd)
    status, output, _ = run('Software reference', decode_args(ffmpeg), cwd)
    if status:
        raise RuntimeError('Software reference decode failed.')
    reference = frame_hashes(output)
    control_status, control_output, _ = run('Software-to-hardware negative control',
                                             decode_args(ffmpeg, hardware_graph=True), cwd)
    if not control_status or any(line.strip() and not line.startswith('#')
                                 for line in control_output.splitlines()):
        raise RuntimeError('Hardware filter failed to reject the software-only control.')
    status, output, trace = run('D3D11VA decode',
                                decode_args(ffmpeg, chosen, hardware_graph=True), cwd)
    if status:
        if 'Failed to create Direct3D device' in trace:
            raise RuntimeError('D3D11VA could not create the selected hardware device.')
        raise RuntimeError('D3D11VA did not complete the required hardware-frame readback.')
    adapter_proof(trace, chosen)
    if frame_hashes(output) != reference:
        raise RuntimeError('D3D11VA readback differs from the software reference.')
    with (cwd / 'synthetic.mp4').open('rb') as media:
        return hashlib.file_digest(media, 'sha256').hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--ffmpeg', type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--adapter', type=int, choices=range(32), metavar='0..31',
                      help='DXGI ordinal, as reported by EnumAdapters')
    mode.add_argument('--list-adapters', action='store_true')
    args = parser.parse_args()
    if sys.platform != 'win32' or c.sizeof(c.c_void_p) != 8:
        parser.exit(1, 'Run this diagnostic in 64-bit Python on Windows.\n')
    try:
        inventory = adapters()
        if args.list_adapters:
            for adapter in inventory:
                print(f'ordinal={adapter.ordinal} PCI={adapter.vendor:04x}:{adapter.device:04x} '
                      f'LUID={adapter.luid:016x} software={int(adapter.software)}')
            print(f'{len(inventory)} DXGI adapters; decode was not requested.')
            return
        if args.ffmpeg is None:
            parser.error('--adapter requires --ffmpeg')
        ffmpeg = args.ffmpeg.resolve(strict=True)
        if not ffmpeg.is_file() or ffmpeg.name.lower() != 'ffmpeg.exe' or len(ffmpeg.drive) != 2:
            raise RuntimeError('Select a local Windows ffmpeg.exe.')
        chosen = select_adapter(inventory, args.adapter)
        with tempfile.TemporaryDirectory(prefix='nico-d3d11va-') as path:
            cwd = Path(path)
            version = pair_version(ffmpeg, cwd)
            digest = verify(ffmpeg, cwd, chosen)
        print(f'FFmpeg {version}; DXGI ordinal={chosen.ordinal} '
              f'PCI={chosen.vendor:04x}:{chosen.device:04x} LUID={chosen.luid:016x}')
        print(f'D3D11VA to CPU NV12 readback: {FRAMES}/{FRAMES} exact pixel hashes, DTS and PTS.')
        print(f'Synthetic fMP4 SHA-256 {digest}')
    except (RuntimeError, OSError) as exc:
        parser.exit(1, f'{exc}\n')


if __name__ == '__main__':
    main()
