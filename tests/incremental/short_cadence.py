r"""Generate and verify two short-GOP synthetic HLS playlists for the real player.

    python3 -B tests/incremental/short_cadence.py /tmp/nico-short-cadence \
        --continuous-pcm /path/to/legacy32s/expected.pcm

The legacy stream_decode_test.v produces expected.pcm with a continuous pure-V
AAC decoder for comparison with short-fragment playback. FFmpeg/ffprobe run
offline. All generated files belong in a temporary folder.
"""

import argparse
import hashlib
import json
from pathlib import Path
import struct
import subprocess

from cadence import adts, reference_page, require
from fixture import SOURCE, continuous_audio, original_video, retime_init, write_fragment

RATE = 48000
GOP = 4
TOTAL_FRAMES = RATE * 24 // 5
BYTES_PER_STEREO_FRAME = 4


def ffmpeg_audio(payload):
    return subprocess.check_output([
        'ffmpeg', '-nostdin', '-v', 'error', '-threads', '1', '-f', 'aac', '-i',
        'pipe:0', '-map', '0:a:0', '-f', 's16le', 'pipe:1',
    ], input=b''.join(map(adts, payload)))


def verify_packets(data, video, audio, first_audio):
    metadata = subprocess.check_output([
        'ffprobe', '-v', 'error', '-show_packets', '-show_entries',
        'packet=stream_index,pos,size,dts,pts', '-of', 'json', 'pipe:0',
    ], input=data)
    packets = json.loads(metadata)['packets']
    for stream, expected in enumerate((video, audio)):
        track = [p for p in packets if p['stream_index'] == stream]
        require(len(track) == len(expected), 'incorrect remuxed packet count')
        for i, (packet, payload) in enumerate(zip(track, expected)):
            offset, size = int(packet['pos']), int(packet['size'])
            require(data[offset:offset + size] == payload, 'remux changed source packet bytes')
            if stream == 1:
                require(packet['dts'] == packet['pts'] == (first_audio + i) * 1024,
                        'remux changed the absolute AAC sample clock')


def verify_trimmed_pcm(data, start, stop, first, last, reference):
    raw = subprocess.check_output([
        'ffmpeg', '-nostdin', '-v', 'error', '-threads', '1', '-i', 'pipe:0',
        '-map', '0:a:0', '-f', 's16le', 'pipe:1',
    ], input=data)
    stride = BYTES_PER_STEREO_FRAME
    require(len(raw) == (last - first) * 1024 * stride, 'FFmpeg fragment PCM length')
    begin = (start - first * 1024) * stride
    trimmed = raw[begin:begin + (stop - start) * stride]
    require(trimmed == reference[start * stride:stop * stride],
            'trimmed fragment PCM differs from continuous FFmpeg decoding')


def reference_colors(data, yuv_hashes):
    # FFmpeg decodes the closed reference GOP. Apply the specified BT.601
    # limited-range integer conversion independently, including opaque alpha.
    raw = subprocess.check_output([
        'ffmpeg', '-nostdin', '-v', 'error', '-threads', '1', '-i', 'pipe:0',
        '-map', '0:v:0', '-fps_mode', 'passthrough', '-threads:v', '1',
        '-pix_fmt', 'yuv420p', '-f', 'rawvideo', 'pipe:1',
    ], input=data)
    width, height = 640, 360
    plane = width * height
    stride = plane * 3 // 2
    require(len(raw) == GOP * stride, 'reference GOP geometry')
    rgba_hashes = {}
    for i, digest in enumerate(yuv_hashes):
        image = raw[i * stride:(i + 1) * stride]
        require(hashlib.sha256(image).hexdigest() == digest, 'raw YUV hash mismatch')
        rgba = bytearray([255]) * (4 * plane)
        for y in range(height):
            for x in range(width):
                p = y * width + x
                uv = y // 2 * (width // 2) + x // 2
                lum = 298 * (image[p] - 16)
                cb = image[plane + uv] - 128
                cr = image[plane + plane // 4 + uv] - 128
                for c, value in enumerate((lum + 409 * cr, lum - 100 * cb - 208 * cr, lum + 516 * cb)):
                    rgba[4 * p + c] = max(0, min(255, (value + 128) >> 8))
        rgba_hashes[digest] = hashlib.sha256(rgba).hexdigest()
    return rgba_hashes


def generate(destination, continuous_path):
    init_source = (SOURCE / 'init.mp4').read_bytes()
    video = original_video(init_source)
    audio = continuous_audio()[:TOTAL_FRAMES // 1024]
    reference_pcm = ffmpeg_audio(audio)
    size = TOTAL_FRAMES * BYTES_PER_STEREO_FRAME
    require(len(reference_pcm) == size, 'continuous FFmpeg output length')
    require(continuous_path.stat().st_size == RATE * 32 * BYTES_PER_STEREO_FRAME,
            'expected complete 32 s continuous V PCM from the legacy fixture verification')
    with continuous_path.open('rb') as f:
        v_pcm = f.read(size)
    delta = max(abs(a[0] - b[0]) for a, b in
                zip(struct.iter_unpack('<h', v_pcm), struct.iter_unpack('<h', reference_pcm)))
    require(delta <= 1, f'continuous V versus FFmpeg PCM differs by {delta} LSB')
    print(f'continuous stereo PCM: {TOTAL_FRAMES} frames, max FFmpeg/V difference {delta} LSB',
          flush=True)

    colors = {}
    for fps in (25, 30):
        output = destination / str(fps)
        output.mkdir(exist_ok=True, parents=True)
        init = retime_init(init_source, fps)
        (output / 'init.mp4').write_bytes(init)
        window = RATE * GOP // fps
        count = TOTAL_FRAMES // window
        require(count <= 40 and count * window == TOTAL_FRAMES, 'playlist bounds')
        lines = ['#EXTM3U', '#EXT-X-VERSION:7', '#EXT-X-TARGETDURATION:1',
                 '#EXT-X-MEDIA-SEQUENCE:0', '#EXT-X-PLAYLIST-TYPE:VOD',
                 '#EXT-X-INDEPENDENT-SEGMENTS', '#EXT-X-MAP:URI="init.mp4"']
        extinf = '0.160' if fps == 25 else '0.133333'
        yuv = []
        sizes = []
        for n in range(count):
            start, stop = n * window, (n + 1) * window
            # A fresh AAC decoder needs the preceding complete window for
            # overlap/add. If a source AU straddles a boundary it is shared too.
            first = max(0, start // 1024 - 1)
            last = (stop + 1023) // 1024
            units = audio[first:last]
            page = write_fragment(n, video, units, first, picture_duration=1)
            require(len(page) <= 256 * 1024, 'short fragment size cap')
            sizes.append(len(page))
            data = init + page
            verify_packets(data, video, units, first)
            verify_trimmed_pcm(data, start, stop, first, last, reference_pcm)
            hashes = reference_page(data, n * GOP, fps, GOP)
            if not colors:
                colors = reference_colors(data, hashes)
            require(hashes == list(colors), 'closed GOP picture or display order differs')
            yuv.extend(hashes)
            name = f'seg{n}.m4s'
            (output / name).write_bytes(page)
            lines.extend((f'#EXTINF:{extinf},', name))
        (output / 'display.sha256').write_text('\n'.join(yuv) + '\n', encoding='ascii')
        (output / 'rgba.sha256').write_text('\n'.join(colors[h] for h in yuv) + '\n', encoding='ascii')
        (output / 'expected.pcm').write_bytes(v_pcm)
        (output / 'ffmpeg.s16le').write_bytes(reference_pcm)
        (output / 'clip.m3u8').write_text('\n'.join(lines + ['#EXT-X-ENDLIST', '']), encoding='ascii')
        print(f'{fps} fps: {count} closed GOPs, {len(yuv)} pictures, '
              f'{min(sizes)}..{max(sizes)} bytes per fragment, {window} stereo frames per fragment',
              flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('--continuous-pcm', type=Path, required=True)
    args = parser.parse_args()
    generate(args.directory, args.continuous_pcm)
