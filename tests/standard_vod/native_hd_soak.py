"""Measure fixed-GOP 24-second synthetic streams through both split VOD limits."""
import argparse
import hashlib
import json
import os
import re
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from statistics import median
import subprocess

from native_aac_tail import lane_bytes
from verify import oracle
from verify_seek import assert_pcm_reference, packets, video_rows

DURATION = 24
FPS = 30
HEIGHTS = (720, 1080)
GOP_SECONDS = (2, 4)
PATTERNS = ('motion', 'low')


def encode(root, height, seconds, pattern):
    width = 1280 if height == 720 else 1920
    level = '3.1' if height == 720 else '4.0'
    source = (f'testsrc2=s={width}x{height}:r={FPS}' if pattern != 'low' else
              f'smptehdbars=s={width}x{height}:r={FPS},scroll=h=0.003:v=0.001')
    rate = (['-b:v', '1160k', '-maxrate', '1550k', '-bufsize', '750k']
            if pattern == 'limited' else ['-crf', '23'])
    name = f'{height}-{seconds}s-{pattern}'
    case = root / name
    case.mkdir(parents=True)
    video = case / 'source.mp4'
    subprocess.run([
        'ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', source,
        '-t', str(DURATION), '-an', '-c:v', 'libx264', '-preset', 'medium', *rate,
        '-profile:v', 'high', '-level:v', level, '-pix_fmt', 'yuv420p', '-threads:v', '1',
        '-g', str(seconds * FPS), '-sc_threshold', '0', '-video_track_timescale', '15360',
        '-movflags', '+empty_moov+default_base_moof+frag_every_frame',
        '-use_editlist', '0', video,
    ], check=True)
    hls = case / 'hls'
    hls.mkdir()
    subprocess.run([
        'ffmpeg', '-nostdin', '-v', 'error', '-i', video, '-f', 'lavfi', '-i',
        f'aevalsrc=0.07*sin(2*PI*431*t)|0.04*sin(2*PI*773*t):s=48000:d={DURATION}:c=stereo',
        '-map', '0:v', '-map', '1:a', '-af', 'asetnsamples=n=1024:p=1',
        '-c:v', 'copy', '-c:a', 'aac', '-aac_pns', '0', '-b:a', '128k',
        '-f', 'hls', '-hls_time', str(seconds), '-hls_playlist_type', 'vod',
        '-hls_segment_type', 'fmp4', '-hls_fmp4_init_filename', 'init-%v.mp4',
        '-hls_segment_filename', 'lane-%v-%02d.m4s', '-master_pl_name', 'master.m3u8',
        '-var_stream_map', 'v:0,agroup:t a:0,agroup:t,name:Tone', 'lane-%v.m3u8',
    ], cwd=hls, check=True)
    print(name, [p.stat().st_size for p in sorted(hls.glob('lane-0-*.m4s'))], flush=True)


def cases():
    return [(height, seconds, pattern) for height in HEIGHTS
            for seconds in GOP_SECONDS for pattern in PATTERNS] + [
                (height, 2, 'limited') for height in HEIGHTS
            ]


def run_probe(command, log, cpu):
    start = time.monotonic()
    with log.open('w') as stream:
        if hasattr(os, 'wait4') and hasattr(os, 'sched_setaffinity'):
            launch = subprocess.Popen(
                command, stdout=stream, stderr=stream,
                preexec_fn=lambda: os.sched_setaffinity(0, {cpu}))
            _, status, usage = os.wait4(launch.pid, 0)
            launch.returncode = os.waitstatus_to_exitcode(status)
            code, rss = launch.returncode, usage.ru_maxrss
        else:
            code = subprocess.run(command, stdout=stream, stderr=stream).returncode
            rss = None
    return code, round(time.monotonic() - start, 3), rss


def ffprobe(data, *flags):
    return json.loads(subprocess.check_output(
        ['ffprobe', '-v', 'error', '-select_streams', 'v:0', *flags,
         '-of', 'json', 'pipe:0'], input=data))


def frame_hashes(data, count):
    if not count:
        return []
    report = subprocess.check_output([
        'ffmpeg', '-nostdin', '-v', 'error', '-xerror', '-threads', '1', '-i', 'pipe:0',
        '-an', '-frames:v', str(count), '-pix_fmt', 'yuv420p', '-fps_mode', 'passthrough',
        '-f', 'framehash', '-hash', 'sha256', 'pipe:1',
    ], input=data, text=False).decode('ascii')
    return [line.split(',')[-1].strip() for line in report.splitlines()
            if line and not line.startswith('#')]


def describe_input(case, expected_gop):
    hls = case / 'hls'
    video = lane_bytes(hls, '0')
    packet_flags = ('-show_packets', '-show_data_hash', 'sha256',
                    '-show_entries', 'packet=dts,pts,duration,flags,data_hash')
    source_video = (case / 'source.mp4').read_bytes()
    original = ffprobe(source_video, *packet_flags)['packets']
    wrapped = ffprobe(video, *packet_flags)['packets']
    assert len(original) == len(wrapped) == DURATION * FPS
    assert [item['data_hash'] for item in original] == [item['data_hash'] for item in wrapped]
    assert [i for i, item in enumerate(wrapped) if 'K' in item['flags']] == list(
        range(0, DURATION * FPS, expected_gop * FPS))
    video_bytes = [path.stat().st_size for path in sorted(hls.glob('lane-0-*.m4s'))]
    audio_bytes = [path.stat().st_size for path in sorted(hls.glob('lane-Tone-*.m4s'))]
    assert len(video_bytes) == DURATION // expected_gop
    print(f'{case.name}: video bytes={video_bytes}, audio bytes={audio_bytes}, '
          f'median video bytes={median(video_bytes):.0f}, '
          f'video stream sha256={hashlib.sha256(video).hexdigest()}', flush=True)
    return video, wrapped


def check_prefix(report, video, wrapped, audio_oracle, cached_video):
    if not report.exists():
        return 0, 0
    rows = packets(report / 'packets.csv')
    output = video_rows(report / 'video.sha256')
    audio_timing, _, audio_pcm = audio_oracle
    video_rows_in_stream = [row[1:] for row in rows if row[0] == 'video']
    audio_rows_in_stream = [row[1:] for row in rows if row[0] == 'audio']
    assert len(output) == len(video_rows_in_stream)
    video_reference_order = sorted((item['pts'], item['dts'], item['duration']) for item in wrapped)
    assert video_rows_in_stream == [(dts, pts, dur)
                                   for pts, dts, dur in video_reference_order[:len(output)]]
    if len(output) not in cached_video:
        reference = frame_hashes(video, len(output))
        cached_video[len(output)] = list(zip(
            [pts for pts, _, _ in video_reference_order[:len(output)]], reference))
    assert output == cached_video[len(output)]
    assert audio_rows_in_stream == audio_timing[:len(audio_rows_in_stream)]
    measured_pcm = (report / 'audio.s16le').read_bytes()
    pcm_count = sum(row[2] for row in audio_rows_in_stream)
    assert len(measured_pcm) == pcm_count * 4
    if measured_pcm:
        _, peak = assert_pcm_reference(measured_pcm, audio_pcm[:len(measured_pcm)])
        assert peak <= 1
    return len(output), pcm_count


def compare_case(probe, case, height, seconds, reports, cpu, expect_plan, skip_codec_timing):
    video, wrapped = describe_input(case, seconds)
    hls = case / 'hls'
    audio_oracle = oracle(lane_bytes(hls, 'Tone'), 'audio', 48000)
    cached_video = {}
    for cap in (256, 512):
        tail = '' if cap == 256 else '-512'
        label = f'{case.name}-{cap}'
        report = reports / label
        log = report.with_suffix('.log')
        code, wall, _ = run_probe([probe, f'--soak-{height}p{tail}', hls, report], log, cpu)
        text = log.read_text()
        emitted, pcm_count = check_prefix(report, video, wrapped, audio_oracle, cached_video)
        end = [line for line in text.splitlines() if line and not line.startswith('peak_rss_KiB=')][-1]
        hwm = re.search(r'(?m)^peak_rss_KiB=(\d+)$', text)
        rss = int(hwm.group(1)) if hwm else None
        assert code in (0, 1)
        if expect_plan:
            pattern = case.name.rsplit('-', 1)[1]
            should_stop = pattern == 'motion' or (pattern == 'limited' and cap == 256)
            if should_stop:
                assert code == 1 and end.startswith('stage=read codec=avc') and emitted == 0, text
            else:
                assert code == 0, text
        if code == 0:
            assert emitted == DURATION * FPS and pcm_count * 4 == len(audio_oracle[2])
            decoded = emitted
        else:
            count = re.search(r'video_decoded=(\d+)', end)
            decoded = int(count.group(1)) if count else 0
        print(f'{label}: exit={code} matched_video={emitted} matched_stereo_pcm={pcm_count} '
              f'wall_s={wall} peak_rss_KiB={rss}; {end}', flush=True)

        if decoded and not skip_codec_timing:
            bench = reports / f'{label}-codec.log'
            result, _, _ = run_probe(
                [probe, f'--decode-prefix-{height}p{tail}', hls, str(decoded)], bench, cpu)
            assert result == 0, bench.read_text()
            ns = int(bench.read_text().split('avc_ns=')[1])
            print(f'{label}: codec_only_frames={decoded} avc_ms={ns / 1e6:.1f} '
                  f'avc_fps={decoded * 1e9 / ns:.2f}', flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('--jobs', type=int, default=2)
    parser.add_argument('--probe', type=Path, help='compare existing fixtures with this native executable')
    parser.add_argument('--reports', type=Path)
    parser.add_argument('--cpu', type=int, help='Linux logical CPU for the native probe')
    parser.add_argument('--skip-codec-timing', action='store_true')
    parser.add_argument('--expect-plan', action='store_true', help='check the expected cap outcomes')
    parser.add_argument('--case', action='append', help='limit to the named fixture, e.g. 720-2s-low')
    args = parser.parse_args()
    root = args.directory.resolve()
    selected = [spec for spec in cases() if not args.case or
                f'{spec[0]}-{spec[1]}s-{spec[2]}' in args.case]
    if not selected:
        parser.error('no cases selected')
    if not args.probe:
        with ThreadPoolExecutor(max_workers=args.jobs) as workers:
            list(workers.map(lambda spec: encode(root, *spec), selected))
        return
    if not args.reports:
        parser.error('--reports is required with --probe')
    reports = args.reports.resolve()
    reports.mkdir(parents=True)
    available = os.sched_getaffinity(0) if hasattr(os, 'sched_getaffinity') else None
    if args.cpu is not None and (available is None or args.cpu not in available):
        parser.error('requested CPU is outside the process affinity')
    cpu = args.cpu if args.cpu is not None else min(available) if available else None
    print(f'cpu_affinity={cpu}', flush=True)
    for height, seconds, pattern in selected:
        case = root / f'{height}-{seconds}s-{pattern}'
        compare_case(args.probe.resolve(), case, height, seconds, reports, cpu, args.expect_plan,
                     args.skip_codec_timing)


if __name__ == '__main__':
    main()
