"""Generate short native x264 streams and verify the local app's tail opt-in."""

from argparse import ArgumentParser
from array import array
from dataclasses import dataclass
import json
from pathlib import Path
import shutil
import struct
import subprocess

import numpy as np

from gui_smoke import RATE, rgba_reference
from local_gui import audio_source, write_lane
from local_headless import check_playback, launch
from verify import boxes, fragment, oracle, single_track_init

FPS = 25
PICTURES = 16
COMPAT = '--x264-tail-compat'
MOTION = 'testsrc2=s=640x360:r=25'
SCROLL = 'testsrc=s=640x360:r=25:decimals=1'
ALIGNMENT_ERROR = 'nonzero codec alignment padding'
SLICE_ERROR = 'AVC access unit allows only filler after its single slice NAL'
SURVEY = (
    ('motion-medium', MOTION, 'medium', '', ALIGNMENT_ERROR),
    ('motion-fast', MOTION, 'fast', '', ALIGNMENT_ERROR),
    ('scroll-medium', SCROLL, 'medium', '', ALIGNMENT_ERROR),
    ('motion-no-b', MOTION, 'medium', 'bframes=0', ALIGNMENT_ERROR),
    ('motion-flat-b', MOTION, 'medium', 'b-pyramid=none', ALIGNMENT_ERROR),
    ('motion-two-slices', MOTION, 'medium', 'slices=2', SLICE_ERROR),
)
COMPAT_REJECTIONS = {
    'motion-medium': ALIGNMENT_ERROR,
    'motion-two-slices': SLICE_ERROR,
}


@dataclass(frozen=True)
class Fixture:
    master: Path
    pictures: list[tuple[int, str]]
    stereo_pcm: bytes
    units: list[tuple[bytes, int]]
    composition_bias: int


def encode_native(native, source, preset, params):
    encode = ['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', source,
              '-frames:v', str(PICTURES), '-c:v', 'libx264', '-preset', preset,
              '-crf', '23', '-profile:v', 'high', '-pix_fmt', 'yuv420p',
              '-threads:v', '1', '-video_track_timescale', str(FPS)]
    if params:
        encode.extend(('-x264-params', params))
    encode.extend(('-movflags', 'empty_moov+default_base_moof+frag_every_frame',
                   '-use_editlist', '0', str(native)))
    subprocess.run(encode, check=True)


def generate(case, source, preset, params, *, save_planes=False, native_source=None, dimensions=(640, 360)):
    case.mkdir()
    native = case / 'native.mp4'
    if native_source is None:
        encode_native(native, source, preset, params)
    else:
        shutil.copyfile(native_source, native)
    data = native.read_bytes()
    first_moof = next(lo - 8 for kind, lo, _ in boxes(data, 0, len(data)) if kind == b'moof')
    packets = json.loads(subprocess.check_output(
        ['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries',
         'packet=dts,pts,pos,size,flags', '-of', 'json', native]))['packets']
    assert [p['dts'] for p in packets] == list(range(PICTURES))
    assert [i for i, packet in enumerate(packets) if 'K' in packet['flags']] == [0]
    units = []
    for packet in packets:
        start, size = int(packet['pos']), int(packet['size'])
        units.append((data[start:start + size], packet['pts'] - packet['dts']))
    bias = max(0, -min(cto for _, cto in units))
    origin = min(p['pts'] for p in packets)
    root = case / 'hls'
    root.mkdir()
    master = root / 'master.m3u8'
    master.write_text(
        '#EXTM3U\n#EXT-X-VERSION:7\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="s",NAME="Tone",URI="audio/main.m3u8"\n'
        f'#EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION={dimensions[0]}x{dimensions[1]},AUDIO="s"\n'
        'video/main.m3u8\n', encoding='ascii', newline='\n')
    init = single_track_init(data[:first_moof], 1)
    # Shift the source clock to share an epoch with the AAC lane. Keep the
    # native access-unit bytes and relative presentation times unchanged.
    video = write_lane(root / 'video/main.m3u8', init, units, FPS, 1, PICTURES, FPS, False,
                       gop_size=PICTURES, composition_bias=bias)
    ai, au = audio_source(PICTURES * RATE // (FPS * 1024), 431, 773)
    audio = write_lane(root / 'audio/main.m3u8', ai, au, RATE, 1024, len(au),
                       (FPS + origin + bias) * RATE // FPS, False)
    if dimensions != (640, 360):
        return Fixture(master, [], b'', units, bias)
    timing, pts, yuv = oracle(video, 'video', FPS)
    assert timing == [(FPS + p['dts'], FPS + bias + p['pts'], 1) for p in packets]
    assert pts == sorted(FPS + bias + p['pts'] for p in packets)
    if save_planes:
        coded = subprocess.check_output([
            'ffmpeg', '-nostdin', '-v', 'error', '-xerror', '-threads', '1',
            '-apply_cropping', '0', '-i', native, '-an', '-pix_fmt', 'yuv420p',
            '-fps_mode', 'passthrough', '-f', 'rawvideo', 'pipe:1',
        ])
        assert len(yuv) == PICTURES * 640 * 360 * 3 // 2
        assert len(coded) == PICTURES * 640 * 368 * 3 // 2
        (case / 'native.yuv').write_bytes(yuv)
        (case / 'native_coded.yuv').write_bytes(coded)
        (case / 'native.packets').write_text(
            ''.join(f"{p['dts']} {p['pts']}\n" for p in packets), encoding='ascii', newline='\n')
    _, _, pcm = oracle(audio, 'audio', RATE)
    expected = array('f', (sample * (0.75 / 32768) for sample in np.frombuffer(pcm, '<i2'))).tobytes()
    pictures = list(zip((value * RATE // FPS for value in pts), rgba_reference(yuv)))
    assert len(pictures) == PICTURES
    return Fixture(master, pictures, expected, units, bias)


def reject(app, fixture, output, expected, *flags):
    result = launch(app, fixture.master, output, *flags)
    assert result.returncode == 1, (result.stdout, result.stderr)
    reason = output.with_suffix('.f32le.error').read_text()
    assert reason in expected, reason
    print(f'{output.stem}: rejected: {reason}', flush=True)


def verify_compat(app, fixture, pcm):
    result = launch(app, fixture.master, pcm, COMPAT)
    assert result.returncode == 0, (result.stdout, result.stderr)
    check_playback(pcm, fixture.pictures, fixture.stereo_pcm, FPS)


def damage_final_slice_byte(fixture, root):
    source = fixture.master.parent
    shutil.copytree(source, root)
    data, cto = fixture.units[0]
    pos = 0
    while pos < len(data):
        size = struct.unpack_from('>I', data, pos)[0]
        end = pos + 4 + size
        assert size > 0 and end <= len(data)
        if data[pos + 4] & 31 == 5:
            assert end == len(data)
            # A nonzero byte past the native CABAC tail, with valid AVCC and
            # container lengths. This byte is never an allowed tail marker.
            damaged = data[:pos] + struct.pack('>I', size + 1) + data[pos + 4:] + b'\x80'
            break
        pos = end
    else:
        raise AssertionError('expected a native IDR slice')
    units = [(damaged, cto), *fixture.units[1:]]
    (root / 'video/part-00.m4s').write_bytes(
        fragment(1, FPS, 1, units, True, gop_size=PICTURES,
                 composition_bias=fixture.composition_bias))
    return Fixture(root / fixture.master.name, fixture.pictures, fixture.stereo_pcm, units,
                   fixture.composition_bias)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--base', type=Path, help='also run the pre-change app against every fixture')
    args = parser.parse_args()
    app, output = args.app.resolve(), args.output.resolve()
    output.mkdir()
    for name, source, preset, params, reason in SURVEY:
        fixture = generate(output / name, source, preset, params, save_planes=name == 'motion-no-b')
        if args.base:
            reject(args.base.resolve(), fixture, output / f'base-{name}.f32le', {reason})
        reject(app, fixture, output / f'strict-{name}.f32le', {reason})
        if name == 'motion-no-b':
            if args.base:
                reject(args.base.resolve(), fixture, output / f'base-compat-{name}.f32le',
                       {'AVC P active reference count exceeds the sequence budget'}, COMPAT)
            verify_compat(app, fixture, output / f'compat-{name}.f32le')
        elif name in COMPAT_REJECTIONS:
            reject(app, fixture, output / f'compat-{name}.f32le', {COMPAT_REJECTIONS[name]}, COMPAT)
    for name, source in (('motion-ip', MOTION), ('scroll-ip', SCROLL)):
        fixture = generate(output / name, source, 'medium', 'bframes=0:ref=1')
        if args.base:
            reject(args.base.resolve(), fixture, output / f'base-{name}.f32le', {ALIGNMENT_ERROR})
        reject(app, fixture, output / f'strict-{name}.f32le', {ALIGNMENT_ERROR})
        verify_compat(app, fixture, output / f'compat-{name}.f32le')
        if name == 'motion-ip':
            damaged = damage_final_slice_byte(fixture, output / 'damaged-hls')
            reject(app, damaged, output / 'damaged-tail.f32le',
                   {ALIGNMENT_ERROR, 'invalid AVC CABAC trailing zero words'}, COMPAT)
    wrong_mode = subprocess.run([app, '--fixture', COMPAT], capture_output=True, text=True, timeout=5)
    assert wrong_mode.returncode == 1 and '--local-split-vod' in wrong_mode.stderr


if __name__ == '__main__':
    main()
