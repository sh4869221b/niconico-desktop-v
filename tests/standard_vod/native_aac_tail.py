"""Generate stock fMP4 HLS with a short final AAC interval and compare pure V."""

import argparse
import csv
import hashlib
import json
from pathlib import Path
import struct
import subprocess
import tempfile

from verify import item, oracle

SOURCE = Path(__file__).with_name('avc480') / 'veryfast-default-stock.mp4'
RATE = 48000
FRAME_SAMPLES = 1024


def generate(root, *, edit_lists, pad, pns=True, audio_seconds="1.067"):
    root.mkdir()
    command = [
        'ffmpeg', '-nostdin', '-v', 'error', '-i', SOURCE, '-f', 'lavfi', '-i',
        f'aevalsrc=0.07*sin(2*PI*431*t)|0.04*sin(2*PI*773*t):s=48000:d={audio_seconds}:c=stereo',
        '-map', '0:v', '-map', '1:a', '-c:v', 'copy', '-c:a', 'aac', '-b:a', '128k',
    ]
    if not pns:
        command += ['-aac_pns', '0']
    if pad:
        command += ['-af', 'asetnsamples=n=1024:p=1']
    command += ['-f', 'hls', '-hls_time', '0.50', '-hls_playlist_type', 'vod',
                '-hls_segment_type', 'fmp4']
    if not edit_lists:
        command += ['-hls_segment_options', 'use_editlist=0']
    command += ['-hls_fmp4_init_filename', 'init-%v.mp4',
                '-hls_segment_filename', 'lane-%v-%02d.m4s',
                '-master_pl_name', 'master.m3u8', '-var_stream_map',
                'v:0,agroup:t a:0,agroup:t,name:Tone', 'lane-%v.m3u8']
    subprocess.run(command, cwd=root, check=True)


def invoke(probe, root, report, *, tail, expected_error=None):
    mode = '--stream-native-480p-tail' if tail else '--stream-native-480p'
    result = subprocess.run([probe, mode, root, report], capture_output=True, text=True)
    if expected_error:
        assert (result.returncode, result.stderr.strip()) == (1, expected_error), result
        print(f'{root.name}: {expected_error}')
    else:
        assert result.returncode == 0, result
        print(result.stdout.strip())


def lane_bytes(root, suffix):
    init = (root / f'init-{suffix}.mp4').read_bytes()
    segments = sorted(root.glob(f'lane-{suffix}-*.m4s'))
    return init + b''.join(path.read_bytes() for path in segments)


def video_hashes(data):
    result = subprocess.check_output([
        'ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_packets',
        '-show_data_hash', 'sha256', '-show_entries', 'packet=data_hash',
        '-of', 'json', 'pipe:0',
    ], input=data)
    return [packet['data_hash'] for packet in json.loads(result)['packets']]


def short_tail_duration(root, expected=16):
    final_segment = sorted(root.glob('lane-Tone-*.m4s'))[-1].read_bytes()
    table = item(item(item(final_segment, b'moof'), b'traf'), b'trun')
    # FFmpeg 7.1.5 writes an explicit duration and size for each audio sample
    # when the final duration differs, with a data offset before the entries.
    flags, count, _ = struct.unpack_from('>IIi', table)
    assert flags == 0x301 and len(table) == 12 + 8 * count
    durations = [row[0] for row in struct.iter_unpack('>II', table[12:])]
    assert durations == [FRAME_SAMPLES] * (count - 1) + [expected]
    return durations[-1]


def verify(root, report, *, short, pcm_limit=1, audio_units=52, expected_tail=16):
    video = lane_bytes(root, '0')
    assert video_hashes(video) == video_hashes(SOURCE.read_bytes())
    expected_video, presented, yuv = oracle(video, 'video', 15360)
    audio = lane_bytes(root, 'Tone')
    duration = short_tail_duration(root, expected_tail) if short else None
    expected_audio, _, pcm = oracle(audio, 'audio', RATE, audio_tail=duration)
    assert len(expected_video) == 32 and len(expected_audio) == audio_units
    if short:
        pcm = pcm[:sum(packet[2] for packet in expected_audio) * 4]

    with (report / 'packets.csv').open(newline='') as handle:
        rows = list(csv.reader(handle))
    for lane, expected in [('video', expected_video), ('audio', expected_audio)]:
        assert sorted(tuple(map(int, row[1:])) for row in rows if row[0] == lane) == expected
    pictures = [line.split() for line in (report / 'video.sha256').read_text().splitlines()]
    assert [int(pts) for pts, _ in pictures] == presented
    size = 854 * 480 * 3 // 2
    assert len(yuv) == size * len(pictures)
    assert [digest for _, digest in pictures] == [
        hashlib.sha256(yuv[offset:offset + size]).hexdigest()
        for offset in range(0, len(yuv), size)
    ]
    actual = (report / 'audio.s16le').read_bytes()
    assert len(actual) == len(pcm)
    differences = [abs(a - b) for (a,), (b,) in zip(
        struct.iter_unpack('<h', actual), struct.iter_unpack('<h', pcm))]
    peak = max(differences)
    if pcm_limit is not None:
        assert peak <= pcm_limit, peak
    print(f'32 pictures exact; {len(actual) // 4} PCM stereo frames, max {peak} LSB; '
          f'{sum(delta > 1 for delta in differences)} components differ by more than 1 LSB')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('probe', type=Path)
    args = parser.parse_args()
    probe = args.probe.resolve()
    with tempfile.TemporaryDirectory(prefix='nico-native-aac-tail-') as directory:
        root = Path(directory)
        default = root / 'native-default'
        generate(default, edit_lists=True, pad=False)
        invoke(probe, default, root / 'default-report', tail=True,
               expected_error='unsupported MP4 box: edts')

        trimmed = root / 'native-short'
        generate(trimmed, edit_lists=False, pad=False, pns=False)
        invoke(probe, trimmed, root / 'rejection-report', tail=False,
               expected_error='split VOD streaming requires whole AAC access units')
        invoke(probe, trimmed, root / 'trimmed-report', tail=True)
        verify(trimmed, root / 'trimmed-report', short=True)

        whole = root / 'native-whole'
        generate(whole, edit_lists=False, pad=True, pns=False)
        invoke(probe, whole, root / 'whole-report', tail=False)
        verify(whole, root / 'whole-report', short=False)

        stock_audio = root / 'native-short-stock-aac'
        generate(stock_audio, edit_lists=False, pad=False)
        invoke(probe, stock_audio, root / 'stock-report', tail=True)
        verify(stock_audio, root / 'stock-report', short=True, pcm_limit=None)

        # Mark the short segment as nonfinal; its AAC presentation interval
        # must be refused before any subsequent fragment could be requested.
        playlist = trimmed / 'lane-Tone.m3u8'
        lines = playlist.read_text().splitlines()
        assert lines[-1] == '#EXT-X-ENDLIST'
        lines[-1:-1] = lines[-3:-1]
        playlist.write_text('\n'.join(lines) + '\n', encoding='ascii')
        invoke(probe, trimmed, root / 'nonterminal-report', tail=True,
               expected_error='split VOD streaming requires whole AAC access units')


if __name__ == '__main__':
    main()
