"""Generate finite split HLS VOD with an unmodified native AVC GOP and continuous AAC."""

import argparse
from pathlib import Path

from verify import SOURCES, fragment, single_track_init, source_samples, unpack_u32, write_master
from fixture import continuous_audio, retime_init

RATE = 48000
AU_FRAMES = 1024
AUDIO_PER_SEGMENT = 45
GOP_PICTURES = 32
PLAY_SECONDS = 32
MAX_SEGMENTS = 40
MAX_RESPONSE = 256 * 1024


def vcl_types(data):
    pos = 0
    result = []
    while pos < len(data):
        size = unpack_u32(data, pos)
        assert size > 0 and pos + 4 + size <= len(data)
        kind = data[pos + 4] & 31
        if kind in (1, 5):
            result.append(kind)
        pos += 4 + size
    return result


def get_video():
    source = SOURCES / 'fourref/48000'
    gop = list(source_samples(source / 'seg0.m4s', 1, 1))[:GOP_PICTURES]
    kinds = [vcl_types(data) for data, cto in gop if cto == 0]
    assert kinds == [[5]] + [[1]] * (GOP_PICTURES - 1)
    return (source / 'init.mp4').read_bytes(), gop


def write_lane(root, lane, init, timescale, duration, units, segment_units, *, video):
    (root / f'{lane}-init.mp4').write_bytes(init)
    manifest = ['#EXTM3U', '#EXT-X-VERSION:7', '#EXT-X-TARGETDURATION:2',
                f'#EXT-X-MEDIA-SEQUENCE:{17 if video else 103}', '#EXT-X-PLAYLIST-TYPE:VOD',
                f'#EXT-X-MAP:URI="{lane}-init.mp4"']
    segments = []
    for sequence, first in enumerate(range(0, len(units), segment_units)):
        name = f'{lane}{sequence}.m4s'
        samples = units[first:first + segment_units]
        payload = fragment(sequence + 1, 2 * timescale + first * duration, duration,
                           samples, video, gop_size=GOP_PICTURES, composition_bias=0)
        assert len(payload) <= MAX_RESPONSE
        (root / name).write_bytes(payload)
        manifest.extend((f'#EXTINF:{len(samples) * duration / timescale:.6f},', name))
        segments.append(payload)
    assert 0 < len(segments) <= MAX_SEGMENTS
    (root / f'{lane}.m3u8').write_text('\n'.join(manifest + ['#EXT-X-ENDLIST', '']), encoding='ascii')
    return init + b''.join(segments)


def generate(root, fps, *, gops=None):
    assert fps in (25, 30)
    count = (PLAY_SECONDS * fps // GOP_PICTURES if gops is None else gops) * GOP_PICTURES
    audio_frames, remainder = divmod(count * RATE, fps)
    audio_units, partial = divmod(audio_frames, AU_FRAMES)
    assert remainder == partial == 0 and 0 < audio_frames <= PLAY_SECONDS * RATE
    root.mkdir()
    write_master(root)
    video_source, gop = get_video()
    video_init = single_track_init(retime_init(video_source, fps), 1)
    audio_init = single_track_init((SOURCES / '48000/init.mp4').read_bytes(), 2)
    audio = continuous_audio()[:audio_units]
    assert len(audio) == audio_units
    return {
        'video': write_lane(root, 'video', video_init, fps, 1, gop * (count // GOP_PICTURES),
                            GOP_PICTURES, video=True),
        'audio': write_lane(root, 'audio', audio_init, RATE, AU_FRAMES, [(au, 0) for au in audio],
                            AUDIO_PER_SEGMENT, video=False),
    }


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    parser.add_argument('--fps', type=int, choices=(25, 30), required=True)
    args = parser.parse_args()
    generate(args.output, args.fps)
