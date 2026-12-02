"""Generate native single-reference High CABAC 360p and FFmpeg reference planes."""

import argparse
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import PARAMS, decode, ffmpeg, idr_source, vcl


WIDTH, HEIGHT = 640, 360
SIZE = WIDTH * HEIGHT * 3 // 2
FPS = 30
SETTINGS = (PARAMS.replace("no-deblock=1", "deblock=0,0")
            .replace("partitions=none", "partitions=i4x4,p8x8,p4x4"))
# A patch amplitude followed by x/y translation in luma pixels.
# The values keep the 4x4 syntax and produce conforming CABAC alignment
# with libx264 r3108. The two zero entries feed the decoded reference back.
STEPS = ((8, 2, 2), (10, 0, 0), (6, 2, 2), (10, 2, 2), (13, 2, 2),
         (6, 2, 2), (16, 2, 2), (0, 0, 0), (6, 2, 2), (10, -2, 2), (0, 0, 0))


def predict_input(reference, index, amplitude, dx, dy):
    result = bytearray()
    offset = 0
    for scale in (1, 2, 2):
        width, height = WIDTH // scale, HEIGHT // scale
        for y in range(height):
            row = offset + min(height - 1, max(0, y + dy // scale)) * width
            for x in range(width):
                col = min(width - 1, max(0, x + dx // scale))
                mb = x * scale // 16 + y * scale // 16 * (WIDTH // 16)
                patch = (mb + 7 * index) % 19 == 0 and x % 16 < 4 and y % 16 < 4
                bump = (amplitude if (x + y) % 2 == 0 else -amplitude) if patch else 0
                result.append(reference[row + col] + bump)
        offset += width * height
    return result


def encode(source, path):
    ffmpeg("-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", f"{WIDTH}x{HEIGHT}",
           "-r", str(FPS), "-i", "pipe:0", "-c:v", "libx264", "-profile:v", "high",
           "-qp", "24", "-x264-params", SETTINGS, "-f", "h264", path, data=source)


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    path = dest / "motion_360p.264"
    source = bytearray(idr_source(WIDTH, HEIGHT, 1, 8))
    encode(source, path)
    expected = decode(path)
    units = vcl(path)
    for index, (amplitude, dx, dy) in enumerate(STEPS, 1):
        source += predict_input(expected[-SIZE:], index, amplitude, dx, dy)
        encode(source, path)
        next_expected = decode(path)
        next_units = vcl(path)
        assert next_units[:-1] == units and next_expected[:-SIZE] == expected
        assert (next_expected[-SIZE:] == expected[-SIZE:]) == (amplitude == 0)
        units, expected = next_units, next_expected
    assert [nal[0] & 31 for nal in units] == [5] + [1] * len(STEPS)
    video = dest / "motion_360p.mp4"
    ffmpeg("-framerate", str(FPS), "-f", "h264", "-i", path, "-c:v", "copy",
           "-bsf:v", "filter_units=remove_types=6|7|8|9", "-movflags",
           "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0", video)
    with tempfile.TemporaryDirectory() as tmp:
        roundtrip = Path(tmp) / "roundtrip.264"
        ffmpeg("-i", video, "-c:v", "copy", "-bsf:v", "h264_mp4toannexb", "-f", "h264", roundtrip)
        assert vcl(roundtrip) == units
    assert decode(video) == expected
    (dest / "motion_360p.yuv").write_bytes(expected)
    coded = ffmpeg("-threads", "1", "-apply_cropping", "0", "-i", video,
                   "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    assert len(coded) == WIDTH * 368 * 3 // 2 * len(units)
    (dest / "motion_360p_coded.yuv").write_bytes(coded)
    unfiltered = decode(video, "nokey")
    assert unfiltered[:SIZE] == expected[:SIZE] and unfiltered[SIZE:] != expected[SIZE:]
    (dest / "motion_360p_unfiltered_p.yuv").write_bytes(unfiltered)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
