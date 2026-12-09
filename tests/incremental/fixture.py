"""Offline generator and loopback-only fault server for the 32 s synthetic V player fixture."""

import argparse
from dataclasses import dataclass
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import struct
import subprocess
import threading
import time

SOURCE = Path(__file__).resolve().parents[2] / 'cmd/niconico-desktop-v/fixtures/reference-b/48000'
SEGMENTS = 20
AUDIO_UNITS = 75
VIDEO_HASHES = (
    '8bb57f4adf95f2f3485dba3794a253d9929685cf568a5df00a5bf0ca2fbae256',
    'bc7d65a62cb7352edbc0aad525e949f1ac579aabe448a7e334ef18e312356f4c',
    'c66d21f1642ab666e89814bd0f06147724d7b5c95944f75df6bd8b12128ae40d',
    'fc5c4341604130b004ed0a21306867ca8e411a0aac1dc0ed2b6543189f8660cd',
)


def box(kind, data):
    return struct.pack('>I4s', 8 + len(data), kind) + data


def fullbox(kind, flags, data):
    return box(kind, struct.pack('>I', flags) + data)


def boxes(data, start, end):
    while start < end:
        size, kind = struct.unpack_from('>I4s', data, start)
        if size < 8 or start + size > end:
            raise ValueError('invalid source MP4 box')
        yield kind, start + 8, start + size
        start += size


def retime_init(source, video_timescale=5):
    data = bytearray(source)
    def children(start, end, name):
        return [(lo, hi) for kind, lo, hi in boxes(data, start, end) if kind == name]

    movie, = children(0, len(data), b'moov')
    updated = 0
    for track in children(*movie, b'trak'):
        mdia, = children(*track, b'mdia')
        handler, _ = children(*mdia, b'hdlr')[0]
        if data[handler + 8:handler + 12] == b'vide':
            mdhd, _ = children(*mdia, b'mdhd')[0]
            if data[mdhd] != 0 or struct.unpack_from('>I', data, mdhd + 12)[0] != 30:
                raise ValueError('unexpected video mdhd')
            struct.pack_into('>I', data, mdhd + 12, video_timescale)
            updated += 1
    if updated != 1:
        raise ValueError('expected one video track')
    return bytes(data)


def packet_payloads(data):
    result = subprocess.check_output(
        ['ffprobe', '-v', 'error', '-show_packets', '-show_entries',
         'packet=stream_index,pos,size', '-of', 'json', 'pipe:0'], input=data)
    tracks = [[], []]
    end = 0
    for packet in sorted(json.loads(result)['packets'], key=lambda p: int(p['pos'])):
        start, size = int(packet['pos']), int(packet['size'])
        if end and end != start:
            raise ValueError('unexpected gap or overlap in fixture payloads')
        end = start + size
        tracks[packet['stream_index']].append(data[start:end])
    if end != len(data):
        raise ValueError('packet lengths do not cover the complete fixture mdat')
    return tracks


def original_video(init):
    frames, _ = packet_payloads(init + (SOURCE / 'seg0.m4s').read_bytes())
    if tuple(hashlib.sha256(frame).hexdigest() for frame in frames) != VIDEO_HASHES:
        raise ValueError('original reference-B AVCC packet identity changed')
    return frames


def continuous_audio():
    # A single encoder invocation preserves both channel histories across boundaries.
    # Keep its initial priming AU and exclude the encoder's final drain AU.
    count = SEGMENTS * AUDIO_UNITS
    encoded = subprocess.check_output([
        'ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i',
        'aevalsrc=0.08*sin(2*PI*443*t)|0.045*sin(2*PI*659*t):s=48000:d=32:c=stereo',
        '-c:a', 'aac', '-profile:a', 'aac_low', '-b:a', '128k',
        '-aac_pns', '0', '-aac_tns', '0', '-aac_is', '0', '-threads:a', '1', '-f', 'adts', 'pipe:1',
    ])
    units = []
    pos = 0
    while pos < len(encoded):
        header = encoded[pos:pos + 7]
        if (len(header) != 7 or header[:2] != b'\xff\xf1' or header[2] >> 2 != 19
                or ((header[2] & 1) << 2 | header[3] >> 6) != 2 or header[6] & 3):
            raise ValueError('expected one stereo 48 kHz AAC-LC raw data block per ADTS frame')
        size = (header[3] & 3) << 11 | header[4] << 3 | header[5] >> 5
        if size <= 7 or pos + size > len(encoded):
            raise ValueError('invalid ADTS length')
        units.append(encoded[pos + 7:pos + size])
        pos += size
    if len(units) != count + 1:
        raise ValueError(f'expected {count + 1} AAC units including drain, got {len(units)}')
    return units[:count]


def fragment(index, video, audio, *, picture_duration=2):
    start = index * AUDIO_UNITS
    first = max(0, start - 1)
    # After segment zero, prime the fresh decoder with the exact preceding AU.
    return write_fragment(index, video, audio[first:start + AUDIO_UNITS], first,
                          picture_duration=picture_duration)


def write_fragment(index, video, samples, first_audio_unit, *, picture_duration):
    def traf(track, base, duration, entries, offset, run_flags):
        tfhd = fullbox(b'tfhd', 0x020008, struct.pack('>II', track, duration))
        tfdt = fullbox(b'tfdt', 0x01000000, struct.pack('>Q', base))
        trun = fullbox(b'trun', run_flags, struct.pack('>Ii', len(entries), offset) + b''.join(entries))
        return box(b'traf', tfhd + tfdt + trun)

    # Each group is an identical closed four-AU IDR/P/reference-B/B GOP.
    if not video or len(video) % 4:
        raise ValueError('expected complete reference-B GOPs')
    display_offsets = (0, 2, -1, -1)
    video_entries = [struct.pack('>IIi', len(au), 0x02000000 if i % 4 == 0 else 0x01010000,
                                 picture_duration * display_offsets[i % 4])
                     for i, au in enumerate(video)]
    audio_entries = [struct.pack('>I', len(au)) for au in samples]
    video_payload = b''.join(video)
    audio_payload = b''.join(samples)

    def moof(offset):
        mfhd = fullbox(b'mfhd', 0, struct.pack('>I', index + 1))
        return box(b'moof', mfhd +
                   traf(1, index * len(video) * picture_duration, picture_duration,
                        video_entries, offset, 0x01000e01) +
                   traf(2, first_audio_unit * 1024, 1024,
                        audio_entries, offset + len(video_payload), 0x0201))

    media_offset = len(moof(0)) + 8
    data = moof(media_offset) + box(b'mdat', video_payload + audio_payload)
    if len(data) != media_offset + len(video_payload) + len(audio_payload):
        raise ValueError('unexpected fragment layout')
    return data


def generate(output):
    """Write the self-contained synthetic VOD into output and return its playlist path."""
    output = Path(output)
    init = (SOURCE / 'init.mp4').read_bytes()
    video = original_video(init)
    audio = continuous_audio()
    output.mkdir(parents=True, exist_ok=True)
    init = retime_init(init)
    (output / 'init.mp4').write_bytes(init)
    lines = ['#EXTM3U', '#EXT-X-VERSION:7', '#EXT-X-TARGETDURATION:2',
             '#EXT-X-MEDIA-SEQUENCE:0', '#EXT-X-PLAYLIST-TYPE:VOD',
             '#EXT-X-INDEPENDENT-SEGMENTS', '#EXT-X-MAP:URI="init.mp4"']
    for index in range(SEGMENTS):
        name = f'seg{index}.m4s'
        data = fragment(index, video, audio)
        first = max(0, index * AUDIO_UNITS - 1)
        expected_audio = audio[first:(index + 1) * AUDIO_UNITS]
        if packet_payloads(init + data) != [video, expected_audio]:
            raise ValueError(f'encapsulated sample payload mismatch in {name}')
        (output / name).write_bytes(data)
        lines.extend(('#EXTINF:1.600,', name))
    path = output / 'clip.m3u8'
    path.write_text('\n'.join(lines + ['#EXT-X-ENDLIST', '']), encoding='ascii')
    return path


@dataclass(frozen=True)
class Request:
    path: str
    segment: int | None
    started: float
    finished: float | None = None
    sent_bytes: int = 0
    truncated: bool = False


class FixtureServer:
    """Serve exact fixture routes on 127.0.0.1. Gate/delay/fault keys are 0-based segment numbers."""

    def __init__(self, directory, *, segment_count=SEGMENTS, gated=(), delays=None, truncate_first=()):
        self.directory = Path(directory)
        self.segment_count = segment_count
        self._gates = {i: threading.Event() for i in gated}
        self._delays = dict(delays or {})
        self._faults = set(truncate_first)
        self._condition = threading.Condition()
        self._requests = []
        self._stopped = threading.Event()

    @property
    def requests(self):
        """Ordered snapshot. Times are seconds from time.monotonic()."""
        with self._condition:
            return tuple(self._requests)

    def wait_requested(self, segment, timeout=10):
        with self._condition:
            return self._condition.wait_for(
                lambda: any(r.segment == segment for r in self._requests), timeout)

    def release(self, segment):
        self._gates[segment].set()

    def __enter__(self):
        fixture = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                match = re.fullmatch(r'/seg(0|[1-9][0-9]?)\.m4s', self.path)
                segment = int(match[1]) if match else None
                if self.path not in ('/clip.m3u8', '/init.mp4') and (
                        segment is None or segment >= fixture.segment_count):
                    self.send_error(404)
                    return
                data = (fixture.directory / self.path[1:]).read_bytes()
                started = time.monotonic()
                with fixture._condition:
                    fault = segment in fixture._faults
                    fixture._faults.discard(segment)
                    index = len(fixture._requests)
                    fixture._requests.append(Request(self.path, segment, started, truncated=fault))
                    fixture._condition.notify_all()
                sent = 0
                try:
                    gate = fixture._gates.get(segment)
                    if gate:
                        gate.wait()
                    if fixture._stopped.wait(fixture._delays.get(segment, 0)):
                        return
                    body = data[:len(data) // 2] if fault else data
                    self.send_response(200)
                    self.send_header('Content-Length', str(len(data)))
                    self.send_header('Content-Type', 'application/vnd.apple.mpegurl'
                                     if self.path == '/clip.m3u8' else 'video/mp4')
                    self.end_headers()
                    self.wfile.write(body)
                    sent = len(body)
                except (BrokenPipeError, ConnectionResetError):
                    pass
                finally:
                    with fixture._condition:
                        fixture._requests[index] = Request(
                            self.path, segment, started, time.monotonic(), sent, fault)
                        fixture._condition.notify_all()

        self._http = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.port = self._http.server_port
        self.url = f'http://127.0.0.1:{self.port}/clip.m3u8'
        self._thread = threading.Thread(target=self._http.serve_forever, daemon=True)
        self._thread.start()
        return self

    def __exit__(self, *exc):
        self._stopped.set()
        for gate in self._gates.values():
            gate.set()
        self._http.shutdown()
        self._http.server_close()
        self._thread.join()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('--serve', action='store_true', help='serve the generated stream over loopback')
    options = parser.parse_args()
    manifest = generate(options.directory)
    print(manifest, flush=True)
    if options.serve:
        with FixtureServer(manifest.parent) as server:
            print(f'Player argument --loopback-player {server.port}', flush=True)
            try:
                threading.Event().wait()
            except KeyboardInterrupt:
                pass
