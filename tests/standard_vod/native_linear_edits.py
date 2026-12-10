"""Measure stock fragmented MP4 edits and independent AAC priming."""

import argparse
import hashlib
import json
from pathlib import Path
import struct
import subprocess
import tempfile
from zipfile import ZipFile

from native_aac_tail import generate, invoke, lane_bytes, short_tail_duration, verify
from verify import item, oracle


def edit_entries(path):
    track = item(item(path.read_bytes(), b'moov'), b'trak')
    entries = item(item(track, b'edts'), b'elst')
    version, count = struct.unpack_from('>II', entries)
    assert version == 0 and len(entries) == 8 + 12 * count
    return list(struct.iter_unpack('>IiI', entries[8:]))


def shifted_lane(root, control, suffix, name, scale, expected_offset):
    data = lane_bytes(root, suffix)
    if name == 'audio':
        tail = short_tail_duration(root)
        assert tail == short_tail_duration(control)
    else:
        tail = None
    shifted, shifted_pts, decoded = oracle(data, name, scale, audio_tail=tail)
    raw, raw_pts, raw_decoded = oracle(
        data, name, scale, audio_tail=tail, ignore_editlist=True)
    plain, plain_pts, plain_decoded = oracle(
        lane_bytes(control, suffix), name, scale, audio_tail=tail)
    assert (raw, raw_pts, raw_decoded) == (plain, plain_pts, plain_decoded)
    assert shifted == [(dts + expected_offset, pts + expected_offset, duration)
                       for dts, pts, duration in raw]
    assert shifted_pts == [pts + expected_offset for pts in raw_pts]
    assert decoded == raw_decoded
    return shifted[0], raw[0]


def confirm_aac_priming(root):
    file = root / 'priming.m4a'
    subprocess.run([
        'ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i',
        'aevalsrc=0.07*sin(2*PI*431*t)|0.04*sin(2*PI*773*t):s=48000:d=1.067:c=stereo',
        '-c:a', 'aac', '-b:a', '128k', '-aac_pns', '0', file,
    ], check=True)
    assert edit_entries(file) == [(1067, 1024, 0x10000)]
    raw_pcm = []
    for ignored, expected_pts in [(0, -1024), (1, 0)]:
        params = ['-ignore_editlist', str(ignored)]
        packets = json.loads(subprocess.check_output([
            'ffprobe', '-v', 'error', *params, '-read_intervals', '%+#1',
            '-show_packets', '-show_entries', 'packet=pts,dts,side_data_list', '-of', 'json', file,
        ]))['packets']
        assert packets[0]['pts'] == packets[0]['dts'] == expected_pts
        side = packets[0].get('side_data_list', [])
        if ignored:
            assert not side
        else:
            assert any(s.get('skip_samples') == 1024 for s in side)
        raw_pcm.append(subprocess.check_output([
            'ffmpeg', '-nostdin', '-v', 'error', *params, '-i', file,
            '-c:a', 'pcm_s16le', '-f', 's16le', 'pipe:1',
        ]))
    assert raw_pcm[0] == raw_pcm[1][1024 * 4:]
    print('Standalone AAC priming: edit discards the first 1024 stereo PCM frames (21.333 ms).')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('probe', type=Path)
    parser.add_argument('--use-ffmpeg715-fixture', action='store_true')
    args = parser.parse_args()
    probe = args.probe.resolve()
    with tempfile.TemporaryDirectory(prefix='nico-native-linear-edit-') as directory:
        root = Path(directory)
        edited = root / 'edits'
        control = root / 'no-edits'
        if args.use_ffmpeg715_fixture:
            archive = Path(__file__).with_name('linear-edits-ffmpeg715.zip')
            assert hashlib.sha256(archive.read_bytes()).hexdigest() == 'c6a94397672c90e377f3b6b691a62c5cf48a719234d807f553935b0ae9706e5c'
            with ZipFile(archive) as fixtures:
                fixtures.extractall(root)
        else:
            generate(edited, edit_lists=True, pad=False, pns=False)
            generate(control, edit_lists=False, pad=False, pns=False)
        assert edit_entries(edited / 'init-0.mp4') == [(66, -1, 0x10000), (0, 1024, 0x10000)]
        assert edit_entries(edited / 'init-Tone.mp4') == [(45, -1, 0x10000), (0, 0, 0x10000)]
        video, raw_video = shifted_lane(edited, control, '0', 'video', 15360, -10)
        audio, raw_audio = shifted_lane(edited, control, 'Tone', 'audio', 48000, 2160)
        assert (video[:2], raw_video[:2]) == ((-10, 1014), (0, 1024))
        assert (audio[:2], raw_audio[:2]) == ((2160, 2160), (0, 0))
        print('Native HLS first DTS/PTS video: 0/1024 -> -10/1014; audio: 0/0 -> 2160/2160.')
        if not args.use_ffmpeg715_fixture:
            confirm_aac_priming(root)
        invoke(probe, edited, root / 'strict-report', tail=True,
               expected_error='unsupported MP4 box: edts')
        report = root / 'edited-report'
        subprocess.run([probe, '--stream-native-480p-linear-edit', edited, report], check=True)
        verify(edited, report, short=True)


if __name__ == '__main__':
    main()
