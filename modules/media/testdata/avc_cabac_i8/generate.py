"""Generate native x264 mixed Intra_4x4/Intra_8x8 reference pictures offline."""

import argparse
from pathlib import Path
import random
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import PARAMS, decode, encode, ffmpeg, grid_source, mux, vcl


SETTINGS = (PARAMS.replace("partitions=none", "partitions=i4x4,i8x8")
            .replace("no-deblock=1", "deblock=3,2"))


def verify_mux(path, video, expected):
    with tempfile.TemporaryDirectory() as tmp:
        roundtrip = Path(tmp) / "roundtrip.264"
        ffmpeg("-i", video, "-c:v", "copy", "-bsf:v", "h264_mp4toannexb", "-f", "h264", roundtrip)
        assert vcl(roundtrip) == vcl(path)
    assert decode(video) == expected


def save(dest, path, name, expected):
    video = dest / (name + ".mp4")
    mux(path, video)
    verify_mux(path, video, expected)
    (dest / (name + ".yuv")).write_bytes(expected)
    unfiltered = decode(video, "all")
    assert unfiltered != expected
    (dest / (name + "_unfiltered.yuv")).write_bytes(unfiltered)


def mixed_sequence(dest, path):
    width, height = 32, 32
    size = width * height * 3 // 2
    rng = random.Random(20)
    source = bytes((x * 5 + y * 3 + rng.randrange(6) + (80 if (x + y) // 5 % 2 else 0)) % 256
                   for scale in (1, 2, 2)
                   for y in range(height // scale) for x in range(width // scale))
    rate = ("-qp", "22")
    encode(source, width, height, path, SETTINGS, rate)
    expected, units = decode(path), vcl(path)
    for dx in (2, 2, 0, 2):
        source += grid_source(expected[-size:], width, height, dx, 0, 0, (0,))
        encode(source, width, height, path, SETTINGS, rate)
        current, nals = decode(path), vcl(path)
        assert current[:-size] == expected and nals[:-1] == units
        assert (current[-size:] == expected[-size:]) == (dx == 0)
        expected, units = current, nals
    assert [nal[0] & 31 for nal in units] == [5, 1, 1, 1, 1]
    save(dest, path, "mixed_i8_32x32", expected)


def encode_360p(source, path):
    settings = (PARAMS.replace("partitions=none", "partitions=i4x4,i8x8,p8x8,p4x4")
                .replace("no-deblock=1", "deblock=0,0"))
    ffmpeg("-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", "640x360", "-r", "30",
           "-i", "pipe:0", "-c:v", "libx264", "-preset", "veryfast", "-profile:v",
           "high", "-qp", "18", "-x264-params", settings, "-f", "h264", path, data=source)


def moving_360p(dest, path):
    source = ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-frames:v", "2",
                   "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    size = 640 * 360 * 3 // 2
    encode_360p(source[:size], path)
    idr, units = decode(path), vcl(path)
    offset = 0
    pan = bytearray()
    for width, height, dx in ((640, 360, 2), (320, 180, 1), (320, 180, 1)):
        for y in range(height):
            row = idr[offset + y * width:offset + (y + 1) * width]
            pan += row[dx:] + row[-1:] * dx
        offset += width * height

    for name, frames in (("pan_i8_360p", source[:size] + pan), ("testsrc2_i8_360p", source)):
        encode_360p(frames, path)
        expected = decode(path)
        assert vcl(path)[:1] == units and expected[:size] == idr
        assert len(expected) == 2 * size and expected[size:] != idr
        assert [nal[0] & 31 for nal in vcl(path)] == [5, 1]
        video = dest / (name + ".mp4")
        ffmpeg("-framerate", "30", "-f", "h264", "-i", path, "-c:v", "copy",
               "-bsf:v", "filter_units=remove_types=6|7|8|9", "-movflags",
               "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0", video)
        verify_mux(path, video, expected)
        if name == "pan_i8_360p":
            (dest / (name + ".yuv")).write_bytes(expected)
            coded = ffmpeg("-threads", "1", "-apply_cropping", "0", "-i", video,
                           "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
            assert len(coded) == 2 * 640 * 368 * 3 // 2
            (dest / "pan_i8_360p_coded.yuv").write_bytes(coded)


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "native.264"
        mixed_sequence(dest, path)
        moving_360p(dest, path)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
