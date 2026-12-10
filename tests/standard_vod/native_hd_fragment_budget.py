"""Check the HD-video-only fragment budget with fixed native HLS and boundary controls."""

import argparse
import hashlib
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
from zipfile import ZipFile

from native_aac_tail import video_hashes
from native_hd_hls import FIXTURES, compare_hd_output, rejected, wrap

STANDARD = 256 * 1024
HD = 512 * 1024


def prepare(source, output, height):
    assert hashlib.sha256(source.read_bytes()).hexdigest() == FIXTURES[height][3]
    wrap(source, output, seconds='0.60', repeat=1)
    hashes = video_hashes(source.read_bytes())
    (output / 'packet-sha256.txt').write_text('\n'.join(hashes) + '\n', encoding='ascii')


def pad_fragment(data, length, *, declared_extra=0):
    padding = length - len(data)
    assert padding >= 8
    return data + struct.pack('>I4s', padding + declared_extra, b'free') + bytes(padding - 8)


def compare_moving(probe, base, report, height):
    video_sizes = [path.stat().st_size for path in sorted(base.glob('lane-0-*.m4s'))]
    audio_sizes = [path.stat().st_size for path in sorted(base.glob('lane-Tone-*.m4s'))]
    assert len(video_sizes) == 2 and all(STANDARD < size <= HD for size in video_sizes)
    assert len(audio_sizes) == 4 and all(0 < size <= STANDARD for size in audio_sizes)
    print(f'{height}p: video fragments {video_sizes}, audio fragments {audio_sizes}', flush=True)
    mode = f'--stream-native-{height}p'
    rejected(probe, mode, base, report / 'without-opt-in', 'default video limit',
             'invalid local fixture resource size')
    hashes = (base / 'packet-sha256.txt').read_text(encoding='ascii').splitlines()
    compare_hd_output(probe, f'{mode}-512', base, report, height, hashes * 2,
                      large_hd_fragments=True)


def compare_boundaries(probe, base, root):
    mode = '--stream-native-1080p-512'
    files = root / 'fixtures'
    shutil.copytree(base, files)
    video = files / 'lane-0-00.m4s'
    audio = files / 'lane-Tone-00.m4s'
    original_video = video.read_bytes()
    original_audio = audio.read_bytes()
    video.write_bytes(pad_fragment(original_video, HD))
    exact = root / 'exact'
    subprocess.run([probe, mode, files, exact], check=True)
    for name in ('video.sha256', 'audio.s16le', 'packets.csv'):
        assert (exact / name).read_bytes() == (root / 'continuous' / name).read_bytes()
    print('Video: 512 KiB accepted with identical pixels, PCM and timings')

    video.write_bytes(pad_fragment(original_video, HD + 1))
    rejected(probe, mode, files, root / 'video-over', 'video actual size 512 KiB + 1',
             'invalid local fixture resource size')
    video.write_bytes(pad_fragment(original_video, HD, declared_extra=1))
    rejected(probe, mode, files, root / 'declared-over', 'MP4 declaration exceeds received bytes',
             'invalid MP4 box size')
    video.write_bytes(original_video)
    audio.write_bytes(pad_fragment(original_audio, STANDARD + 1))
    rejected(probe, mode, files, root / 'audio-over', 'audio still capped at 256 KiB',
             'invalid local fixture resource size')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('probe', type=Path)
    parser.add_argument('--inputs-720p', type=Path)
    parser.add_argument('--inputs-1080p', type=Path)
    parser.add_argument('--use-ffmpeg715-fixture', action='store_true')
    args = parser.parse_args()
    if not args.use_ffmpeg715_fixture and not (args.inputs_720p and args.inputs_1080p):
        parser.error('provide both source directories or the fixed CI fixtures')
    with tempfile.TemporaryDirectory(prefix='nico-native-hd-budget-') as directory:
        base = Path(directory)
        if args.use_ffmpeg715_fixture:
            archive = Path(__file__).with_name('hd-moving-ffmpeg715.zip')
            assert hashlib.sha256(archive.read_bytes()).hexdigest() == 'a4f508a274350e44123381542c77143c6bf62e17bdaf6c0ca5ed4148e0b18032'
            with ZipFile(archive) as fixtures:
                fixtures.extractall(base)
        for height, inputs in [(720, args.inputs_720p), (1080, args.inputs_1080p)]:
            source = base / str(height)
            if not args.use_ffmpeg715_fixture:
                prepare(inputs.resolve() / 'medium.mp4', source, height)
            report = base / f'{height}-reports'
            report.mkdir()
            compare_moving(args.probe.resolve(), source, report, height)
            if height == 1080:
                compare_boundaries(args.probe.resolve(), source, report)


if __name__ == '__main__':
    main()
