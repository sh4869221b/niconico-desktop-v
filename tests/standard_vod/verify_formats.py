"""Reject synthetic format mismatches through the real split-VOD headless entry."""
import argparse
from pathlib import Path
import re
import struct
import subprocess
import tempfile

from verify import TRACKS, generate


def substitute(data, old, new):
    assert data.count(old) == 1, 'unexpected synthetic resource shape'
    return data.replace(old, new, 1)


def other_sample_entry(data, expected, replacement):
    # stsd's version, entry count and size precede the entry's fourcc.
    offset = data.index(b'stsd') + 16
    assert data[offset:offset + 4] == expected
    return data[:offset] + replacement + data[offset + 4:]


def no_map(data):
    return re.sub(rb'^#EXT-X-MAP:[^\n]*\n', b'', data, flags=re.M)


def rejected(probe, root, resource, data, category, error):
    original = resource.read_bytes()
    output = root / category
    try:
        resource.write_bytes(data)
        run = subprocess.run([probe, '--stream', root, output], capture_output=True, text=True)
    finally:
        resource.write_bytes(original)
    assert run.returncode != 0 and run.stderr.strip() == error, (category, run.stderr)
    # No decoded image or audio was written even if the stream needed a lane
    # before discovering its mismatch.
    for name in ('video.sha256', 'audio.s16le', 'packets.csv'):
        path = output / name
        assert not path.exists() or path.stat().st_size == 0, category
    print(f'{category}: rejected')


def verify(probe, root):
    generate(root)
    master = root / 'master.m3u8'
    audio_list = root / 'audio.m3u8'
    video_init = root / 'video-init.mp4'
    audio_init = root / 'audio-init.mp4'
    master_bytes = master.read_bytes()
    audio_bytes = audio_list.read_bytes()
    video_config = video_init.read_bytes()
    audio_config = audio_init.read_bytes()
    args = [probe, '--stream', root]

    rejected(probe, root, master, b'<html>synthetic metadata response</html>\n',
             'non_hls', 'missing HLS header')
    rejected(probe, root, audio_list,
             substitute(audio_bytes, b'#EXT-X-ENDLIST', b'#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n#EXT-X-ENDLIST'),
             'protected_hls', 'protected HLS segments are unsupported')
    rejected(probe, root, audio_list, no_map(audio_bytes),
             'missing_init_map', 'missing HLS segment metadata or segment limit exceeded')
    rejected(probe, root, master,
             substitute(master_bytes, b',URI="audio.m3u8"', b''),
             'no_separate_audio', 'split VOD requires one distinct external audio playlist')
    rejected(probe, root, video_init, struct.pack('>I4s4sI', 16, b'ftyp', b'isom', 0),
             'missing_mp4_initialization', 'missing MP4 moov box')
    rejected(probe, root, video_init, b'\x1a\x45\xdf\xa3' + bytes(12),
             'non_mp4_initialization', 'invalid MP4 box size')
    source = TRACKS['video'][0]
    rejected(probe, root, video_init, (source / 'init.mp4').read_bytes(),
             'multiplexed_initialization', 'split VOD initialization must contain one matching track')
    rejected(probe, root, audio_init, video_config,
             'incorrect_lane', 'split VOD initialization must contain one matching track')
    rejected(probe, root, video_init, other_sample_entry(video_config, b'avc1', b'hvc1'),
             'unsupported_video_entry', 'unsupported MP4 sample entry')
    rejected(probe, root, audio_init, other_sample_entry(audio_config, b'mp4a', b'Opus'),
             'unsupported_audio_entry', 'unsupported MP4 sample entry')

    # The implementation uses initialization bytes rather than the master hint.
    # Evidence from this synthetic contradiction never classifies service videos.
    master.write_bytes(substitute(master_bytes, b'avc1.64001e,mp4a.40.2', b'hvc1.1.6.L93.B0,mp4a.40.2'))
    try:
        completed = subprocess.run([*args, root / 'codec-hint'], capture_output=True, text=True, check=True)
        assert completed.stdout.splitlines()[-1] == 'video=48 audio=75 common=74/30..122/30'
    finally:
        master.write_bytes(master_bytes)
    print('codec_hint: selected initialization bytes determine the actual decoder')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('probe', type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='nico-guest-format-') as folder:
        verify(args.probe.resolve(), Path(folder))


if __name__ == '__main__':
    main()
