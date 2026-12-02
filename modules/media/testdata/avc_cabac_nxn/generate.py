"""Regenerate native x264 mixed I4/I16 and negative Intra_8x8 fixtures offline."""

import argparse
from pathlib import Path
import random
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import PARAMS, decode, encode, grid_source, mux, vcl


INTRA4 = PARAMS.replace("partitions=none", "partitions=i4x4")
FILTERED = INTRA4.replace("no-deblock=1", "deblock=3,2")
BOUNDARIES = ((64, 16, 21), (16, 64, 6), (64, 32, 16), (32, 64, 4),
              (64, 48, 0), (48, 64, 8))


def mixed_source(width, height, variant):
    return bytes(
        57 + 8 * plane + ((x // 3 * 7 + y // 3 * 13 + x * y % 27) % (32 + variant)
                          if (x * scale // 16 + y * scale // 16) % 2
                          else 8 * int((x // 4 + y // 4) % 3 == 0 and x % 4 < 2))
        for plane, scale in enumerate((1, 2, 2))
        for y in range(height // scale) for x in range(width // scale)
    )


def reverse_source():
    return bytes(
        64 + 5 * plane + ((x // 3 * 13 + y // 3 * 7 + x * y % 29) % 36
                          if x * scale < 16 and y * scale < 16
                          else 8 * int(x % 4 < 2 and (x // 4 + y // 4) % 3 == 0))
        for plane, scale in enumerate((1, 2, 2))
        for y in range(32 // scale) for x in range(32 // scale)
    )


def corner_change(reference, increment, shift):
    target = bytearray()
    offset = 0
    for plane, scale in enumerate((1, 2, 2)):
        stride = 32 // scale
        for y in range(stride):
            for x in range(stride):
                dx = shift // scale if x < 16 // scale and y < 16 // scale else 0
                delta = increment if plane == 0 and x < 4 and y < 4 and (x + y) % 2 == 0 else 0
                target.append(reference[offset + y * stride + min(stride - 1, x + dx)] + delta)
        offset += stride ** 2
    return bytes(target)


def append_frame(path, width, height, source, frame):
    prior, units = decode(path), vcl(path)
    source += frame
    encode(source, width, height, path, FILTERED)
    current = decode(path)
    assert current[:-len(frame)] == prior and vcl(path)[:-1] == units
    return source, current[-len(frame):]


def save(dest, path, name, control=False):
    video = dest / (name + ".mp4")
    mux(path, video)
    pixels = decode(video)
    assert pixels == decode(path)
    (dest / (name + ".yuv")).write_bytes(pixels)
    if control:
        (dest / (name + "_unfiltered.yuv")).write_bytes(decode(video, "all"))


def motion_sequence(dest, path, width, height, variant):
    first = mixed_source(width, height, variant)
    encode(first, width, height, path, FILTERED)
    idr = decode(path)
    if width == 32:
        second = corner_change(idr, 3, 2)
    else:
        second = grid_source(idr, width, height, 2, 0, 5, (0,))
    source, p1 = append_frame(path, width, height, first, second)
    if width == 32:
        third = corner_change(p1, 9, 0)
    else:
        third = grid_source(p1, width, height, 0, 0, 5, (15,))
    source, p2 = append_frame(path, width, height, source, third)
    _, p3 = append_frame(path, width, height, source, p2)
    assert idr != p1 and p1 != p2 and p3 == p2
    save(dest, path, f"mixed_{width}x{height}", control=True)


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "native.264"
        motion_sequence(dest, path, 32, 32, 2)
        motion_sequence(dest, path, 64, 64, 18)
        for width, height, variant in BOUNDARIES:
            first = mixed_source(width, height, variant)
            encode(first, width, height, path, FILTERED)
            idr = decode(path)
            _, p1 = append_frame(path, width, height, first, idr)
            assert idr == p1
            save(dest, path, f"mixed_{width}x{height}")
        encode(reverse_source(), 32, 32, path, FILTERED)
        save(dest, path, "mixed_reverse")

        rng = random.Random(20)
        texture = bytes((x * 5 + y * 3 + rng.randrange(6) + (80 if (x + y) // 5 % 2 else 0)) % 256
                        for scale in (1, 2, 2) for y in range(16 // scale) for x in range(16 // scale))
        encode(texture, 16, 16, path, INTRA4, ("-qp", "39"))
        mux(path, dest / "unsupported_i8.mp4")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
