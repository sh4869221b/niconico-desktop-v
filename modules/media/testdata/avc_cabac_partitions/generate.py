"""Regenerate native x264 CABAC half-partition sequences and filter controls."""

import argparse
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import PARAMS, decode, encode, mux, vcl


PARAMETERS = (PARAMS.replace("partitions=none", "partitions=p8x8")
              .replace("no-deblock=1", "deblock=0,0").replace("keyint=90", "keyint=100")
              + ":me=umh:subme=7")


def texture(width, height, variation):
    return bytes(70 + ((x * 9 + y * 11 + x * y % (45 + variation) + plane * 53) % 200) // 4
                 for plane, scale in enumerate((1, 2, 2))
                 for y in range(height // scale) for x in range(width // scale))


def shift_halves(reference, width, height):
    # Move the bottom of macroblock column 1 right and the left of column 2 down.
    target = bytearray()
    offset = 0
    for scale in (1, 2, 2):
        w, h = width // scale, height // scale
        for y in range(h):
            for x in range(w):
                dx = 2 // scale if x * scale // 16 == 1 and y * scale % 16 >= 8 else 0
                dy = 2 // scale if x * scale // 16 == 2 and x * scale % 16 < 8 else 0
                target.append(reference[offset + min(h - 1, y + dy) * w + x + dx])
        offset += w * h
    return target


def patch_luma(reference, width, x, y, amount):
    target = bytearray(reference)
    for row in range(4):
        for col in range(row % 2, 4, 2):
            target[(y + row) * width + x + col] += amount
    return target


def append_frame(path, width, height, qp, source, frame):
    before, units = decode(path), vcl(path)
    source += frame
    encode(source, width, height, path, PARAMETERS, ("-qp", str(qp)))
    current = decode(path)
    assert current[:-len(frame)] == before and vcl(path)[:-1] == units
    return source, current[-len(frame):]


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "native.h264"
        for name, height, variation, qp in (("split_64x64", 64, 0, 24), ("residual_64x32", 32, 2, 19)):
            width = 64
            source = texture(width, height, variation)
            encode(source, width, height, path, PARAMETERS, ("-qp", str(qp)))
            idr = decode(path)
            source, p1 = append_frame(path, width, height, qp, source, shift_halves(idr, width, height))
            # The second fixture codes a luma block immediately above the 16x8 seam.
            if height == 32:
                third = patch_luma(shift_halves(p1, width, height), width, 16, 4, 7)
            else:
                third = patch_luma(p1, width, 0, 0, 13)
            source, p2 = append_frame(path, width, height, qp, source, third)
            _, p3 = append_frame(path, width, height, qp, source, p2)
            assert idr != p1 and p1 != p2 and p3 == p2
            assert [nal[0] & 31 for nal in vcl(path)] == [5, 1, 1, 1]
            video = dest / (name + ".mp4")
            mux(path, video)
            reference = decode(video)
            unfiltered = decode(video, "nokey")
            assert reference == idr + p1 + p2 + p3
            assert unfiltered[:len(idr)] == idr and unfiltered != reference
            (dest / (name + ".yuv")).write_bytes(reference)
            (dest / (name + "_unfiltered_p.yuv")).write_bytes(unfiltered)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
