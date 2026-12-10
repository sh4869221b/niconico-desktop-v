"""Copy the previously verified synthetic HD AVC fixtures into edited fMP4 HLS."""

import argparse
import hashlib
from pathlib import Path
import subprocess
import tempfile
from zipfile import ZipFile

from native_aac_tail import lane_bytes, video_hashes
from native_edited_seek import AUDIO_RATE, VIDEO_RATE, bounds, verify_target
from verify import oracle
from verify_seek import assert_pcm_reference, packets, video_rows

FIXTURES = {
    720: (1280, 24,
          'fdeb992a4e6348b20570c937f092a6cdd950b208db921d299a1e10ff7b3eebf5',
          '3a6e1270af37bdc712bfa166a993c071cc5144dc70adedf1a901333cda7f225f'),
    1080: (1920, 20,
           'ca760b28d2958b04e137a7b9b30fd106db726b7b30217a28c61ce4ae17d0ebe7',
           '8d40066baec99a34ed26e090875345f6582cc1e3ec372cac6955542754ed04cf'),
}


def wrap(source, root, *, seconds, repeat):
    root.mkdir()
    subprocess.run([
        'ffmpeg', '-nostdin', '-v', 'error', '-stream_loop', str(repeat), '-i', source,
        '-f', 'lavfi', '-i',
        'aevalsrc=0.07*sin(2*PI*431*t)|0.04*sin(2*PI*773*t):s=48000:d=2:c=stereo',
        '-map', '0:v', '-map', '1:a', '-af', 'asetnsamples=n=1024:p=1',
        '-c:v', 'copy', '-c:a', 'aac', '-aac_pns', '0', '-b:a', '128k',
        '-f', 'hls', '-hls_time', seconds, '-hls_playlist_type', 'vod',
        '-hls_segment_type', 'fmp4', '-hls_fmp4_init_filename', 'init-%v.mp4',
        '-hls_segment_filename', 'lane-%v-%02d.m4s', '-master_pl_name', 'master.m3u8',
        '-var_stream_map', 'v:0,agroup:t a:0,agroup:t,name:Tone', 'lane-%v.m3u8',
    ], cwd=root, check=True)


def rejected(probe, mode, root, report, stage, message):
    run = subprocess.run([probe, mode, root, report], capture_output=True, text=True)
    assert run.returncode == 1 and run.stderr.strip() == message, (stage, run)
    print(f'{stage}: {message}')


def prepare_resolution(inputs, root, height):
    _, _, low_hash, medium_hash = FIXTURES[height]
    source = (inputs / 'low.mp4').read_bytes()
    assert hashlib.sha256(source).hexdigest() == low_hash
    (root / 'source-low.mp4').write_bytes(source)
    for interval, label in [('0.45', 'too-short-target'), ('0.60', 'low')]:
        wrap(inputs / 'low.mp4', root / label, seconds=interval, repeat=1)
    medium = inputs / 'medium.mp4'
    assert hashlib.sha256(medium.read_bytes()).hexdigest() == medium_hash
    wrap(medium, root / 'medium', seconds='0.60', repeat=0)


def test_resolution(probe, root, height):
    _, gop, low_hash, _ = FIXTURES[height]
    source = (root / 'source-low.mp4').read_bytes()
    assert hashlib.sha256(source).hexdigest() == low_hash
    mode = f'--stream-native-{height}p'
    rejected(probe, mode, root / 'too-short-target', root / 'bad-playlist', 'playlist',
             'invalid HLS target duration')

    low = root / 'low'
    rejected(probe, '--stream-native-480p-linear-edit', low, root / 'default-size',
             'decoder initialization without HD opt-in',
             'High AVC CABAC picture exceeds the supported macroblock dimensions')
    rejected(probe, f'{mode}-strict', low, root / 'strict-avc',
             'AVC decoding with strict CABAC alignment', 'nonzero codec alignment padding')

    expected_hashes = video_hashes(source)
    assert len(expected_hashes) == gop
    compare_hd_output(probe, mode, low, root, height, expected_hashes * 2)
    size = (root / 'medium' / 'lane-0-00.m4s').stat().st_size
    assert size > 256 * 1024
    rejected(probe, mode, root / 'medium', root / 'medium-rejected',
             f'video fragment admission ({size} bytes)', 'invalid local fixture resource size')


def compare_hd_output(probe, mode, media, root, height, expected_hashes,
                      *, large_hd_fragments=False):
    width = FIXTURES[height][0]
    report = root / 'continuous'
    subprocess.run([probe, mode, media, report], check=True)
    video = lane_bytes(media, '0')
    assert video_hashes(video) == expected_hashes
    video_timing, display, yuv = oracle(video, 'video', VIDEO_RATE)
    audio_timing, _, pcm = oracle(lane_bytes(media, 'Tone'), 'audio', AUDIO_RATE)
    assert len(video_timing) == len(display) == len(expected_hashes) and len(audio_timing) == 95
    rows = packets(report / 'packets.csv')
    for lane, reference in [('video', video_timing), ('audio', audio_timing)]:
        assert sorted(row[1:] for row in rows if row[0] == lane) == reference

    size = width * height * 3 // 2
    assert len(yuv) == size * len(display)
    reference_video = [(pts, hashlib.sha256(yuv[i * size:(i + 1) * size]).hexdigest())
                       for i, pts in enumerate(display)]
    pictures = video_rows(report / 'video.sha256')
    assert pictures == reference_video
    pcm_v = (report / 'audio.s16le').read_bytes()
    _, peak = assert_pcm_reference(pcm_v, pcm)
    print(f'linear {height}p: {len(pictures)} exact pictures, {len(pcm_v) // 4} '
          f'stereo PCM frames, max {peak} LSB, matching DTS/PTS on both tracks')

    vr = bounds(media, '0', video_timing)
    ar = bounds(media, 'Tone', audio_timing)
    assert len(vr) == 2 and len(ar) == 4
    for name, tick, scale in [('video-idr', vr[1][0], VIDEO_RATE),
                              ('audio-boundary', ar[1][0], AUDIO_RATE)]:
        verify_target(probe, media, root / name, tick, scale, vr, ar,
                      (pictures, rows, pcm_v), (reference_video, pcm), height=height,
                      large_hd_fragments=large_hd_fragments)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('probe', type=Path)
    parser.add_argument('--inputs-720p', type=Path)
    parser.add_argument('--inputs-1080p', type=Path)
    parser.add_argument('--use-ffmpeg715-fixture', action='store_true')
    args = parser.parse_args()
    if not args.use_ffmpeg715_fixture and not (args.inputs_720p and args.inputs_1080p):
        parser.error('provide both source directories or the fixed CI fixtures')
    with tempfile.TemporaryDirectory(prefix='nico-native-hd-hls-') as directory:
        base = Path(directory)
        if args.use_ffmpeg715_fixture:
            archive = Path(__file__).with_name('hd-hls-ffmpeg715.zip')
            assert hashlib.sha256(archive.read_bytes()).hexdigest() == '45f3af46159d11b30a81c86092a61fef782a921cd62e915d7e138589c3295a45'
            with ZipFile(archive) as fixtures:
                fixtures.extractall(base)
        for height, inputs in [(720, args.inputs_720p), (1080, args.inputs_1080p)]:
            root = base / str(height)
            if not args.use_ffmpeg715_fixture:
                root.mkdir()
                prepare_resolution(inputs.resolve(), root, height)
            test_resolution(args.probe.resolve(), root, height)


if __name__ == '__main__':
    main()
