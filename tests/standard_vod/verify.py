"""Rewrap checked-in synthetic AVC/AAC; use FFmpeg/ffprobe only as oracles."""

import argparse
import csv
from fractions import Fraction
import hashlib
from itertools import islice
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'incremental'))
from fixture import box, boxes, fullbox

SOURCES = Path(__file__).resolve().parents[2] / 'cmd/niconico-desktop-v/fixtures'
TRACKS = {
    'video': (SOURCES / 'earlier-b/48000', 1, 30, 24, 2, 72, 1, '0.800000', 17),
    'audio': (SOURCES / '48000', 2, 48000, 25, 3, 74 * 1600, 1024, '0.533333', 103),
}


def children(data):
    return [(kind, data[start:end]) for kind, start, end in boxes(data, 0, len(data))]


def item(data, kind):
    result, = (body for name, body in children(data) if name == kind)
    return result


def unpack_u32(data, offset=0):
    return struct.unpack_from('>I', data, offset)[0]


def single_track_init(data, track):
    movie = []
    for kind, body in children(item(data, b'moov')):
        if kind == b'trak':
            header = item(body, b'tkhd')
            if header[0] != 0:
                raise ValueError('unexpected fixture track header version')
            if unpack_u32(header, 12) != track:
                continue
            # Track IDs belong to each initialization object; both outputs use 1.
            body = body.replace(box(b'tkhd', header),
                                box(b'tkhd', header[:12] + struct.pack('>I', 1) + header[16:]), 1)
        if kind == b'mvex':
            trex, = (v for k, v in children(body) if k == b'trex' and unpack_u32(v, 4) == track)
            body = box(b'trex', trex[:4] + struct.pack('>I', 1) + trex[8:])
        movie.append(box(kind, body))
    return box(b'ftyp', item(data, b'ftyp')) + box(b'moov', b''.join(movie))


def source_samples(path, track, duration):
    data = path.read_bytes()
    moof, = ((lo, hi) for name, lo, hi in boxes(data, 0, len(data)) if name == b'moof')
    mdat, = ((lo, hi) for name, lo, hi in boxes(data, 0, len(data)) if name == b'mdat')
    traf, = (body for kind, body in children(data[slice(*moof)])
             if kind == b'traf' and unpack_u32(item(body, b'tfhd'), 4) == track)
    tfhd, trun = item(traf, b'tfhd'), item(traf, b'trun')
    version_flags, count, offset = struct.unpack_from('>IIi', trun)
    if unpack_u32(tfhd) != 0x020038 or version_flags not in (0x1000A05, 0x201, 0x301, 0x601):
        raise ValueError('unexpected checked-in fixture fragment layout')
    flags = version_flags & 0xFFFFFF
    cursor = 12 + (4 if flags & 4 else 0)
    pos = moof[0] - 8 + offset
    for _ in range(count):
        run_duration = unpack_u32(trun, cursor) if flags & 0x100 else unpack_u32(tfhd, 8)
        cursor += 4 if flags & 0x100 else 0
        size = unpack_u32(trun, cursor)
        cursor += 4
        cursor += 4 if flags & 0x400 else 0
        cto = struct.unpack_from('>i', trun, cursor)[0] if flags & 0x800 else 0
        cursor += 4 if flags & 0x800 else 0
        if run_duration != duration or size == 0 or not mdat[0] <= pos < pos + size <= mdat[1]:
            raise ValueError('unexpected checked-in fixture sample')
        yield data[pos:pos + size], cto
        pos += size
    if cursor != len(trun):
        raise ValueError('unexpected checked-in fixture run length')


def fragment(sequence, dts, duration, samples, video, *, gop_size=8, composition_bias=2):
    def moof(offset):
        tfhd = fullbox(b'tfhd', 0x020008, struct.pack('>II', 1, duration))
        tfdt = fullbox(b'tfdt', 0x01000000, struct.pack('>Q', dts))
        if video:
            entries = b''.join(struct.pack('>III', len(data),
                                           0x02000000 if i % gop_size == 0 else 0x01010000,
                                           cto + composition_bias)
                               for i, (data, cto) in enumerate(samples))
        else:
            entries = b''.join(struct.pack('>I', len(data)) for data, _ in samples)
        trun = fullbox(b'trun', 0xE01 if video else 0x201,
                       struct.pack('>Ii', len(samples), offset) + entries)
        mfhd = fullbox(b'mfhd', 0, struct.pack('>I', sequence))
        return box(b'moof', mfhd + box(b'traf', tfhd + tfdt + trun))

    styp = box(b'styp', b'msdh\0\0\0\0msdhmsix')
    return styp + moof(len(moof(0)) + 8) + box(b'mdat', b''.join(data for data, _ in samples))


def write_master(root):
    (root / 'master.m3u8').write_text(
        '#EXTM3U\n#EXT-X-VERSION:7\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="stereo",NAME="Tone",DEFAULT=YES,AUTOSELECT=YES,URI="audio.m3u8"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=640x360,CODECS="avc1.64001e,mp4a.40.2",AUDIO="stereo"\n'
        'video.m3u8\n', encoding='ascii', newline='\n')


def generate(root, *, long=False):
    write_master(root)
    streams = {}
    for lane, (source, track, timescale, per_segment, count, first_dts, duration, _, sequence) in TRACKS.items():
        init = single_track_init((source / 'init.mp4').read_bytes(), track)
        (root / f'{lane}-init.mp4').write_bytes(init)
        motion = lane == 'video'
        sizes = ([24, 24, 16, 16] if motion else [25] * 5) if long else [per_segment] * count
        total = sum(sizes)
        if motion:
            gop = list(source_samples(source / 'seg0.m4s', track, duration))
            assert len(gop) == 8 and sorted(i + cto for i, (_, cto) in enumerate(gop)) == list(range(8))
            units = gop * (total // len(gop))
        else:
            units = list(islice((sample for i in range(3)
                                 for sample in source_samples(source / f'seg{i}.m4s', track, duration)),
                                total))
        assert len(units) == total
        lines = ['#EXTM3U', '#EXT-X-VERSION:7', '#EXT-X-TARGETDURATION:1',
                 f'#EXT-X-MEDIA-SEQUENCE:{sequence}', '#EXT-X-PLAYLIST-TYPE:VOD',
                 f'#EXT-X-MAP:URI="{lane}-init.mp4"']
        fragments = []
        start = 0
        for i, size in enumerate(sizes):
            name = f'{lane}{i}.m4s'
            data = fragment(i + 1, first_dts + start * duration, duration,
                            units[start:start + size], motion)
            start += size
            length = f'{size * duration / timescale:.6f}'
            assert len(data) <= 256 * 1024
            (root / name).write_bytes(data)
            lines.extend((f'#EXTINF:{length},', name))
            fragments.append(data)
        (root / f'{lane}.m3u8').write_text('\n'.join(lines + ['#EXT-X-ENDLIST', '']), encoding='ascii', newline='\n')
        streams[lane] = init + b''.join(fragments)
    return streams


def oracle(data, lane, timescale, *, audio_tail=None, ignore_editlist=False):
    edit = ['-ignore_editlist', '1'] if ignore_editlist else []
    packet_info = json.loads(subprocess.check_output(
        ['ffprobe', '-v', 'error', *edit, '-show_packets', '-show_frames', '-show_streams',
         '-show_entries', 'stream=time_base:packet=dts,pts,duration:frame=pts,nb_samples',
         '-of', 'json', 'pipe:0'], input=data))
    assert [stream['time_base'] for stream in packet_info['streams']] == [f'1/{timescale}']
    packets = [entry for entry in packet_info['packets_and_frames'] if entry['type'] == 'packet']
    frames = [entry for entry in packet_info['packets_and_frames'] if entry['type'] == 'frame']
    lengths = {int(frame['pts']): int(frame['nb_samples']) for frame in frames} if lane == 'audio' else {}
    # ffprobe 7.1 omits the first AAC packet duration. Check the decoder's
    # sample count for each AAC frame and use it for any missing packet entry.
    timings = []
    for index, packet in enumerate(packets):
        dts, pts = int(packet['dts']), int(packet['pts'])
        duration = int(packet['duration']) if 'duration' in packet else lengths[pts]
        if lane == 'audio':
            frame_length = lengths[pts]
            if audio_tail is not None and index == len(packets) - 1:
                # MOV demuxers may report the trun presentation length or
                # the decoded AAC frame length for the same final AU.
                assert 0 < audio_tail < frame_length
                assert duration in (audio_tail, frame_length), (duration, audio_tail, frame_length)
                duration = audio_tail
            else:
                assert duration == frame_length
        timings.append((dts, pts, duration))
    output_format = ['-fps_mode', 'passthrough', '-pix_fmt', 'yuv420p', '-f', 'rawvideo'] if lane == 'video' else [
        '-acodec', 'pcm_s16le', '-f', 's16le']
    raw = subprocess.check_output(
        ['ffmpeg', '-nostdin', '-v', 'error', '-threads', '1', *edit, '-i', 'pipe:0',
         '-threads', '1', *output_format, 'pipe:1'], input=data)
    return timings, [int(frame['pts']) for frame in frames], raw


def compare_oracle(streams, output, rows, streaming):
    for lane, (_, _, scale, per_segment, count, _, duration, _, _) in TRACKS.items():
        expected, presentation, decoded = oracle(streams[lane], lane, scale)
        measured = [tuple(map(int, row[1:])) for row in rows if row[0] == lane]
        if streaming:
            measured.sort()  # Compare source DTS/PTS independently of the presentation-order log.
        assert measured == expected and len(measured) == count * per_segment
        assert all(packet[2] == duration for packet in expected)
        if lane == 'video':
            size = 640 * 360 * 3 // 2
            assert len(decoded) == size * len(expected)
            pictures = [line.split() for line in (output / 'video.sha256').read_text().splitlines()]
            assert [int(pts) for pts, _ in pictures] == presentation == sorted(pts for _, pts, _ in expected)
            assert [digest for _, digest in pictures] == [
                hashlib.sha256(decoded[offset:offset + size]).hexdigest()
                for offset in range(0, len(decoded), size)]
            print(f'video: {len(expected)} packets DTS/PTS/duration, {len(decoded)} YUV bytes exact by frame SHA-256')
        else:
            actual = (output / 'audio.s16le').read_bytes()
            assert len(actual) == len(decoded) == len(expected) * duration * 4
            differences = [abs(a[0] - b[0]) for a, b in zip(
                struct.iter_unpack('<h', actual), struct.iter_unpack('<h', decoded))]
            assert max(differences) <= 1
            print(f'audio: {len(expected)} packets DTS/PTS/duration, {len(differences) // 2} stereo frames, '
                  f'{sum(delta != 0 for delta in differences)}/{len(differences)} components differ, '
                  f'max {max(differences)} LSB')


def verify(probe, root, streaming, native_only):
    streams = generate(root)
    output = root / 'report'
    command = [probe, '--stream', root] if streaming else [probe, root]
    result = subprocess.run([*command, output], check=True, capture_output=True, text=True)
    lines = result.stdout.splitlines()
    assert lines[-1] == 'video=48 audio=75 common=74/30..122/30'
    if streaming:
        assert lines[0] == 'first_video_pts=74/30 decoded=1 video_fragments=1'
        stats = {key: int(value) for key, value in
                 (entry.split('=') for entry in lines[1].split())}
        assert stats['present_peak'] == 3 and 1 <= stats['dpb_peak'] <= 4
        assert stats['combined_peak'] == 12 and stats['blocked'] > 0
        assert stats['video_stalls'] == 1 and stats['audio_stalls'] == 2 and stats['retried'] == 3
    print(result.stdout.strip())
    with (output / 'packets.csv').open(newline='') as report:
        rows = list(csv.reader(report))
    if streaming:
        source_times = [Fraction(int(pts), TRACKS[lane][2]) for lane, _, pts, _ in rows]
        assert source_times == sorted(source_times)
    if not native_only:
        compare_oracle(streams, output, rows, streaming)
    else:
        assert (output / 'audio.s16le').stat().st_size == 76800 * 4
        assert len((output / 'video.sha256').read_text().splitlines()) == 48

    paths = sorted(root.glob('audio*.m4s'))
    original = [path.read_bytes() for path in paths]

    def shift_dts(path, source, amount):
        data = bytearray(source)
        offset = data.index(b'tfdt') + 8
        struct.pack_into('>Q', data, offset, struct.unpack_from('>Q', data, offset)[0] + amount)
        path.write_bytes(data)

    try:
        shift_dts(paths[1], original[1], 1)
        result = subprocess.run([*command, root / 'report-gap'], capture_output=True, text=True)
        assert result.returncode != 0 and 'discontinuous decode timeline' in result.stderr
        print('reject: +1 audio tick at a segment boundary')
        for path, data in zip(paths, original):
            shift_dts(path, data, 1024)
        offset_output = root / 'report-offset'
        result = subprocess.run([*command, offset_output], check=True, capture_output=True, text=True)
        assert result.stdout.splitlines()[-1] == 'video=48 audio=75 common=119424/48000..122/30'
        assert (offset_output / 'audio.s16le').read_bytes() == (output / 'audio.s16le').read_bytes()
        assert (offset_output / 'video.sha256').read_bytes() == (output / 'video.sha256').read_bytes()
        print('offset: +1024 audio ticks retained; common range starts at 119424/48000')
        result = subprocess.run([*command, output], capture_output=True, text=True)
        assert result.returncode != 0 and 'output directory must be new' in result.stderr
        assert (output / 'packets.csv').is_file()
        print('reject: pre-existing output directory')

    finally:
        for path, data in zip(paths, original):
            path.write_bytes(data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('probe', type=Path, help='compiled V probe')
    parser.add_argument('--stream', action='store_true', help='exercise the bounded streaming API')
    parser.add_argument('--native-only', action='store_true',
                        help='run the native assertions without the independent FFmpeg comparison')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='nico-split-vod-') as root:
        verify(args.probe.resolve(), Path(root), args.stream, args.native_only)


if __name__ == '__main__':
    main()
