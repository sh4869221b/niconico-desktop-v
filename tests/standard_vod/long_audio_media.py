"""Generate and qualify long synthetic media for Windows audio QA.

FFmpeg and its companion ffprobe are test tools used before starting the app.
"""

from argparse import ArgumentParser
from array import array
from fractions import Fraction
from hashlib import sha256
from math import ceil, gcd, sin, tau
from pathlib import Path
import json
import subprocess
import sys


DURATION = 180
RATE = 48_000
TONE = 440
AMPLITUDE = 4095
AAC_FRAME = 1024
CHANNELS = 2
PCM_FRAME_BYTES = 2 * CHANNELS
NOMINAL_FRAMES = DURATION * RATE
SEGMENT_SECONDS = 2
VIDEO_RATE = 25
VIDEO_FRAMES = DURATION * VIDEO_RATE

MASTER = """#EXTM3U
#EXT-X-VERSION:7
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Synthetic",DEFAULT=YES,AUTOSELECT=YES,URI="audio.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=1000000,RESOLUTION=640x360,CODECS="avc1.64001e,mp4a.40.2",AUDIO="audio"
video.m3u8
"""


def require(condition, message):
    if not condition:
        raise ValueError(message)


def load_hls(folder):
    """Return flat URI-to-bytes assets for windows_watch_gui.upstream."""
    root = Path(folder) / 'hls'
    files = {path.name: path.read_bytes() for path in sorted(root.iterdir()) if path.is_file()}
    for name in ('master.m3u8', 'video.m3u8', 'audio.m3u8', 'video.mp4', 'audio.mp4'):
        require(name in files, f'missing HLS asset {name}')
    for track in ('video', 'audio'):
        playlist = files[f'{track}.m3u8'].decode('ascii')
        segments = [line for line in playlist.splitlines() if line and not line.startswith('#')]
        require(segments and all(name.endswith('.m4s') and name in files for name in segments),
                f'missing {track} HLS segments')
    return files


def generate(ffmpeg, output):
    output.mkdir()
    hls = output / 'hls'
    hls.mkdir()
    base = [str(ffmpeg), '-nostdin', '-hide_banner', '-v', 'error', '-xerror']
    subprocess.run(base + [
        '-filter_threads', '1',
        '-f', 'lavfi', '-i', f'testsrc=size=640x360:rate={VIDEO_RATE}:duration={DURATION}',
        '-f', 'lavfi', '-i', f'sine=frequency={TONE}:sample_rate={RATE}:duration={DURATION}',
        '-c:v', 'libx264', '-threads:v', '1', '-pix_fmt', 'yuv420p',
        '-profile:v', 'high', '-level:v', '3.0', '-bf', '0',
        '-g', str(VIDEO_RATE * SEGMENT_SECONDS), '-sc_threshold', '0',
        '-af', 'pan=stereo|FL=c0|FR=c0', '-c:a', 'aac', '-b:a', '128k',
        '-fflags', '+bitexact', '-movflags', '+faststart', 'tone.mp4',
    ], cwd=output, check=True)
    for name, selector in (('video', '0:v:0'), ('audio', '0:a:0')):
        subprocess.run(base + [
            '-i', str(output / 'tone.mp4'), '-map', selector, '-c', 'copy',
            '-f', 'hls', '-hls_playlist_type', 'vod', '-hls_time', str(SEGMENT_SECONDS),
            '-hls_segment_type', 'fmp4', '-hls_fmp4_init_filename', name + '.mp4',
            '-hls_segment_filename', name + '%03d.m4s', name + '.m3u8',
        ], cwd=hls, check=True)
    (hls / 'master.m3u8').write_bytes(MASTER.encode('ascii'))


def inspect(ffprobe, source, selector, *options):
    result = subprocess.check_output([
        str(ffprobe), '-v', 'error', '-select_streams', selector, *options,
        '-of', 'json', str(source),
    ])
    return json.loads(result)


def check_stream(streams, fields, name):
    require(len(streams) == 1 and all(streams[0].get(key) == value for key, value in fields.items()),
            f'{name}: unexpected stream layout')


def audio_packets(ffprobe, source, first_pts):
    info = inspect(ffprobe, source, 'a:0', '-show_streams', '-show_packets',
                   '-show_data_hash', 'SHA256', '-show_entries',
                   'stream=codec_name,profile,sample_rate,channels,time_base:packet=pts,data_hash')
    check_stream(info['streams'], {
        'codec_name': 'aac', 'profile': 'LC', 'sample_rate': str(RATE),
        'channels': CHANNELS, 'time_base': f'1/{RATE}',
    }, source.name)
    packets = info['packets']
    require(len(packets) == ceil(NOMINAL_FRAMES / AAC_FRAME) + 1,
            f'{source.name}: unexpected AAC packet count {len(packets)}')
    for index, packet in enumerate(packets):
        require(int(packet['pts']) == first_pts + index * AAC_FRAME,
                f'{source.name}: AAC timestamp discontinuity at packet {index}')
    return [packet['data_hash'] for packet in packets]


def video_packets(ffprobe, source):
    info = inspect(ffprobe, source, 'v:0', '-show_streams', '-show_packets',
                   '-show_data_hash', 'SHA256', '-show_entries',
                   'stream=codec_name,profile,level,width,height,r_frame_rate,time_base:packet=pts,dts,data_hash')
    check_stream(info['streams'], {
        'codec_name': 'h264', 'profile': 'High', 'level': 30, 'width': 640,
        'height': 360, 'r_frame_rate': f'{VIDEO_RATE}/1',
    }, source.name)
    ticks_per_frame = 1 / (Fraction(info['streams'][0]['time_base']) * VIDEO_RATE)
    packets = info['packets']
    require(len(packets) == VIDEO_FRAMES, f'{source.name}: unexpected video packet count {len(packets)}')
    for index, packet in enumerate(packets):
        pts = index * ticks_per_frame
        require(int(packet['pts']) == int(packet['dts']) == pts,
                f'{source.name}: video timestamp discontinuity at packet {index}')
    return [packet['data_hash'] for packet in packets]


def pcm_presented(ffmpeg, source, priming_frames):
    # Stream aligned nominal PCM into a byte hash; check each channel against
    # an analytic 440 Hz sine in 25 ms windows throughout the interior.
    reference = [AMPLITUDE * sin(tau * TONE * frame / RATE)
                 for frame in range(RATE // gcd(TONE, RATE))]
    window_frames = len(reference)
    edge_frames = 2 * AAC_FRAME
    worst_error = [0.0, 0.0]
    reference_energy = sum(sample * sample for sample in reference)
    digest = sha256()
    with subprocess.Popen([
        str(ffmpeg), '-nostdin', '-v', 'error', '-xerror', '-i', str(source),
        '-map', '0:a:0', '-c:a', 'pcm_s16le', '-f', 's16le', 'pipe:1',
    ], stdout=subprocess.PIPE) as decoder:
        try:
            priming = decoder.stdout.read(priming_frames * PCM_FRAME_BYTES)
            require(len(priming) == priming_frames * PCM_FRAME_BYTES, f'{source.name}: missing priming')
            for offset in range(0, NOMINAL_FRAMES, window_frames):
                data = decoder.stdout.read(window_frames * PCM_FRAME_BYTES)
                require(len(data) == window_frames * PCM_FRAME_BYTES, f'{source.name}: truncated nominal PCM')
                digest.update(data)
                if offset < edge_frames or offset + window_frames > NOMINAL_FRAMES - edge_frames:
                    continue
                samples = array('h', data)
                if sys.byteorder == 'big':
                    samples.byteswap()
                for channel in range(CHANNELS):
                    energy = sum((sample - target) ** 2
                                 for sample, target in zip(samples[channel::CHANNELS], reference))
                    error = (energy / reference_energy) ** 0.5
                    worst_error[channel] = max(worst_error[channel], error)
                    require(error < 0.10, f'{source.name}: tone mismatch at frame {offset}, channel {channel}: {error:.3%}')
            max_padding = (-NOMINAL_FRAMES) % AAC_FRAME
            tail = decoder.stdout.read((max_padding + 1) * PCM_FRAME_BYTES)
            require(len(tail) <= max_padding * PCM_FRAME_BYTES and len(tail) % PCM_FRAME_BYTES == 0,
                    f'{source.name}: unexpected PCM tail length {len(tail)} bytes')
        except BaseException:
            decoder.kill()
            raise
        require(decoder.wait() == 0, f'{source.name}: PCM decode failed')
    return digest.hexdigest(), len(tail) // PCM_FRAME_BYTES, worst_error


def verify(ffmpeg, ffprobe, output):
    mp4 = output / 'tone.mp4'
    master = output / 'hls' / 'master.m3u8'
    assets = load_hls(output)
    require(mp4.stat().st_size < 20 * 1024 * 1024, 'fixture MP4 exceeds 20 MiB')
    require(video_packets(ffprobe, mp4) == video_packets(ffprobe, master),
            'AVC packet hash/order mismatch after HLS remux')
    mp4_packets = audio_packets(ffprobe, mp4, -AAC_FRAME)
    hls_packets = audio_packets(ffprobe, master, 0)
    require(mp4_packets == hls_packets, 'AAC packet hash/order mismatch after HLS remux')
    mp4_pcm, mp4_tail, mp4_error = pcm_presented(ffmpeg, mp4, 0)
    hls_pcm, hls_tail, hls_error = pcm_presented(ffmpeg, master, AAC_FRAME)
    require(mp4_pcm == hls_pcm, 'nominal PCM differs after HLS remux')
    print(f'{DURATION}s, {VIDEO_FRAMES} identical ordered AVC and {len(mp4_packets)} identical ordered AAC packets')
    print(f'MP4 {mp4.stat().st_size} bytes; HLS {sum(map(len, assets.values()))} bytes, '
          f'{sum(name.startswith("video") and name.endswith(".m4s") for name in assets)} video / '
          f'{sum(name.startswith("audio") and name.endswith(".m4s") for name in assets)} audio segments')
    print(f'PCM SHA-256 {mp4_pcm}, {NOMINAL_FRAMES} identical stereo frames at {RATE} Hz')
    for name, priming, tail, error in (('MP4', 0, mp4_tail, mp4_error), ('HLS', AAC_FRAME, hls_tail, hls_error)):
        print(f'{name}: decoded priming {priming}, trailing padding {tail} frames; '
              f'max interior tone-reference RMS error L/R {error[0]:.2%}/{error[1]:.2%}')


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('ffmpeg', type=Path)
    parser.add_argument('output', type=Path, help='fresh output directory with existing parent')
    args = parser.parse_args()
    ffmpeg = args.ffmpeg.resolve(strict=True)
    ffprobe = ffmpeg.with_name('ffprobe' + ffmpeg.suffix).resolve(strict=True)
    output = args.output.resolve()
    generate(ffmpeg, output)
    verify(ffmpeg, ffprobe, output)


if __name__ == '__main__':
    main()
