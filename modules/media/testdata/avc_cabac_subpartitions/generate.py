"""Generate native x264 P_8x8 reference sequences and filter controls offline."""

import argparse
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import PARAMS, decode, encode, mux, vcl


P_PARAMS = (PARAMS.replace("no-deblock=1", "deblock=0,0")
            .replace("keyint=90", "keyint=100") + ":me=umh:subme=7")
EDGE_PARAMS = (PARAMS.replace("partitions=none", "partitions=p8x8,p4x4,i4x4")
               .replace("no-deblock=1", "deblock=3,3") + ":me=umh:subme=9")


def shifted(reference, width, height, smaller):
    vectors = ((0, 0), (-2, 0), (0, 2), (2, 0), (0, -2), (2, 2), (-2, -2))
    target = bytearray()
    offset = 0
    for scale in (1, 2, 2):
        w, h = width // scale, height // scale
        for y in range(h):
            for x in range(w):
                a, b = x * scale % 16, y * scale % 16
                region = a // 8 + 2 * (b // 8)
                sub = (0, b % 8 // 4, a % 8 // 4, a % 8 // 4 + 2 * (b % 8 // 4))[region]
                index = region + (sub if smaller else 0)
                dx, dy = vectors[index] if x * scale // 16 in (1, 2) else (0, 0)
                sx, sy = min(w - 1, max(0, x + dx // scale)), min(h - 1, max(0, y + dy // scale))
                target.append(reference[offset + sy * w + sx])
        offset += w * h
    return target


def patch(reference, width, amount):
    # Add a checkerboard residual at luma x=20..23, y=8..11.
    for row in range(4):
        for col in range(row % 2, 4, 2):
            reference[(8 + row) * width + 20 + col] += amount
    return reference


def append_frame(path, width, height, params, rate, source, frame):
    previous, original_nals = decode(path), vcl(path)
    source += frame
    encode(source, width, height, path, params, rate)
    current = decode(path)
    assert current[:-len(frame)] == previous and vcl(path)[:-1] == original_nals
    return source, current[-len(frame):]


def save(dest, path, name, picture_size):
    video = dest / (name + ".mp4")
    mux(path, video)
    picture = decode(video)
    unfiltered = decode(video, "nokey")
    assert picture == decode(path)
    assert picture[:picture_size] == unfiltered[:picture_size] and picture != unfiltered
    (dest / (name + ".yuv")).write_bytes(picture)
    (dest / (name + "_unfiltered_p.yuv")).write_bytes(unfiltered)


def sequence(dest, path, height, qp, divisor, smaller, p2_patch):
    width = 64
    partitions = "p8x8,p4x4" if smaller else "p8x8"
    params = P_PARAMS.replace("partitions=none", f"partitions={partitions}")
    rate = ("-qp", str(qp))
    source = bytes(70 + ((x * 9 + y * 11 + x * y % 45 + plane * 53) % 200) // divisor
                   for plane, scale in enumerate((1, 2, 2))
                   for y in range(height // scale) for x in range(width // scale))
    encode(source, width, height, path, params, rate)
    idr = decode(path)
    second = patch(shifted(idr, width, height, smaller), width, 7)
    source, p1 = append_frame(path, width, height, params, rate, source, second)
    third = patch(shifted(p1, width, height, smaller), width, p2_patch)
    source, p2 = append_frame(path, width, height, params, rate, source, third)
    _, p3 = append_frame(path, width, height, params, rate, source, p2)
    assert idr != p1 and p1 != p2 and p3 == p2
    assert [nal[0] & 31 for nal in vcl(path)] == [5, 1, 1, 1]
    name = "mixed_64x32" if smaller else "squares_64x64"
    save(dest, path, name, len(idr))


def isolated_edge(dest, path, vertical):
    source = bytes(45 + 5 * plane + (6 * x + 4 * y + x * y % 8) % 155
                   for plane, scale in enumerate((1, 2, 2))
                   for y in range(16 // scale) for x in range(16 // scale))
    rate = ("-qp", "22")
    encode(source, 16, 16, path, EDGE_PARAMS, rate)
    idr = decode(path)
    next_picture = bytearray()
    offset = 0
    for scale in (1, 2, 2):
        w = 16 // scale
        for y in range(w):
            for x in range(w):
                dx = 2 // scale if vertical and x * scale < 4 else 0
                dy = 2 // scale if not vertical and y * scale < 4 else 0
                next_picture.append(idr[offset + min(w - 1, y + dy) * w + min(w - 1, x + dx)])
        offset += w * w
    append_frame(path, 16, 16, EDGE_PARAMS, rate, source, next_picture)
    save(dest, path, "edge_x4" if vertical else "edge_y4", len(idr))


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "native.h264"
        sequence(dest, path, 32, 26, 5, True, 19)
        sequence(dest, path, 64, 24, 4, False, 11)
        isolated_edge(dest, path, False)
        isolated_edge(dest, path, True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
