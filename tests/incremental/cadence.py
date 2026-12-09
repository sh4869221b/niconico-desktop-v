"""Generate two 1.6 s, 25/30 fps reference-B pages and offline FFmpeg oracles.

Run at the repository root with the pinned V compiler:
    python3 -B tests/incremental/cadence.py /tmp/cadence
    v -prod -cc gcc -path "$PWD/modules|@vlib|@vmodules" -o /tmp/cadence/probe tests/incremental/cadence_probe
    /tmp/cadence/probe /tmp/cadence/25
    /tmp/cadence/probe /tmp/cadence/30

The printed nanoseconds cover demux and the strict per-AU decoders. They exclude
reference comparisons, PCM oracle decoding, RGBA conversion, queues and playback.
Generated fixtures and reference data are temporary. FFmpeg is an offline test tool.
"""
import argparse
import json
from pathlib import Path
import subprocess

from fixture import (AUDIO_UNITS, SOURCE, continuous_audio, fragment, original_video,
                     packet_payloads, retime_init)


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def adts(au):
    # MPEG-4 AAC-LC, 48 kHz, stereo, no CRC, one raw_data_block.
    size = len(au) + 7
    require(size < 8192, 'oversize synthetic AAC unit')
    return bytes((0xff, 0xf1, 0x4c, 0x80 | size >> 11, (size >> 3) & 0xff,
                  (size & 7) << 5 | 0x1f, 0xfc)) + au


def reference_page(data, first, fps, count):
    meta = subprocess.check_output(
        ['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_packets', '-show_streams',
         '-show_entries', 'packet=dts,pts,flags:stream=time_base,width,height', '-of', 'json',
         'pipe:0'], input=data)
    meta = json.loads(meta)
    stream, = meta['streams']
    require((stream['width'], stream['height'], stream['time_base']) == (640, 360, f'1/{fps}'),
            'ffprobe stream description')
    packets = meta['packets']
    require(len(packets) == count, 'ffprobe picture count')
    # libavformat adds one tick to every PTS on this signed-CTS fragmented MP4.
    # Compare DTS absolutely and presentation offsets relative to the first IDR.
    pts_bias = packets[0]['pts'] - first
    require(pts_bias in (0, 1), 'unexpected FFmpeg signed-CTS bias')
    for i, packet in enumerate(packets):
        display = (0, 3, 1, 2)[i % 4]
        require(packet['dts'] == first + i and packet['pts'] - pts_bias == first + i // 4 * 4 + display,
                'ffprobe decode or presentation timeline')
        require(('K' in packet['flags']) == (i % 4 == 0), 'ffprobe sync sample')
    raw = subprocess.check_output(
        ['ffmpeg', '-nostdin', '-v', 'error', '-copyts', '-threads', '1', '-i', 'pipe:0', '-map', '0:v:0',
         '-fps_mode', 'passthrough', '-pix_fmt', 'yuv420p', '-threads:v', '1', '-f', 'framehash',
         '-hash', 'sha256', 'pipe:1'], input=data)
    hashes = []
    lines = raw.decode('ascii').splitlines()
    require(f'#tb 0: 1/{fps}' in lines, 'FFmpeg picture time base')
    for line in lines:
        if line.startswith('#'):
            continue
        _, _, pts, duration, size, digest = (field.strip() for field in line.split(','))
        require(int(pts) - pts_bias == first + len(hashes) and int(duration) == 1,
                'FFmpeg display timestamp/duration')
        require(int(size) == 345600 and len(digest) == 64, 'ffmpeg picture geometry/hash')
        hashes.append(digest)
    require(len(hashes) == count and len(set(hashes[:4])) == 4
            and hashes == hashes[:4] * (count // 4), 'FFmpeg presentation sequence')
    return hashes


def generate(destination):
    source = (SOURCE / 'init.mp4').read_bytes()
    gop = original_video(source)
    # Reuse exactly the audio AUs of the legacy 32 s test; no resets at 1.6 s.
    audio = continuous_audio()[:2 * AUDIO_UNITS]
    pcm = subprocess.check_output(['ffmpeg', '-nostdin', '-v', 'error', '-f', 'aac', '-i',
                                   'pipe:0', '-map', '0:a:0', '-f', 's16le', 'pipe:1'],
                                  input=b''.join(map(adts, audio)))
    require(len(pcm) == 2 * AUDIO_UNITS * 1024 * 4, 'continuous FFmpeg PCM length')
    for fps in (25, 30):
        output = destination / str(fps)
        output.mkdir(parents=True, exist_ok=True)
        init = retime_init(source, fps)
        pictures = gop * (fps * 8 // 5 // 4)
        hashes = []
        for page in range(2):
            data = fragment(page, pictures, audio, picture_duration=1)
            require(packet_payloads(init + data) ==
                    [pictures, audio[max(0, page * AUDIO_UNITS - 1):(page + 1) * AUDIO_UNITS]],
                    'remuxed AU payload/overlap')
            hashes.extend(reference_page(init + data, page * len(pictures), fps, len(pictures)))
            (output / f'seg{page}.m4s').write_bytes(data)
            print(f'{fps} fps page {page}: {len(pictures)} video samples, {len(data)} bytes', flush=True)
        (output / 'init.mp4').write_bytes(init)
        (output / 'clip.m3u8').write_text(
            '#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:0\n'
            '#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI="init.mp4"\n'
            '#EXTINF:1.600,\nseg0.m4s\n#EXTINF:1.600,\nseg1.m4s\n#EXT-X-ENDLIST\n', encoding='ascii')
        (output / 'display.sha256').write_text('\n'.join(hashes) + '\n', encoding='ascii')
        (output / 'ffmpeg.s16le').write_bytes(pcm)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    generate(parser.parse_args().directory)
