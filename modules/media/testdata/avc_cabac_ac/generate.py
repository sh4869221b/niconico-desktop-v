"""Generate synthetic High CABAC I16 and P AC reference sequences offline."""

import argparse
import hashlib
from pathlib import Path
import re
import subprocess
import tempfile


PARAMS = ("threads=1:ref=1:bframes=0:cabac=1:8x8dct=1:partitions=none:"
          "weightp=0:no-deblock=1:keyint=90:scenecut=0:ipratio=1")
CASES = (
    ("single", 16, 16, 1, 8, False),
    ("left", 32, 16, 2, 14, False),
    ("top", 16, 32, 1, 8, False),
    ("left_motion", 32, 16, 2, 14, True),
    ("top_motion", 16, 32, 1, 8, True),
)
IDR_HASHES = {
    (16, 16): "7014e20fddcb38e191d501529c6683d0cc0238535d7fe040f2ffe0ce461029c9",
    (32, 16): "9c7e552e8b1a8925b38aa963b887a67529145a58585c3e6552d3935b82a1794a",
    (16, 32): "9d7e4136db6929cd98a9c729434e5e882e1e49440dded48fc9e1d0b2bf12d67b",
}


def ffmpeg(*args, data=None):
    return subprocess.run(
        ["ffmpeg", "-loglevel", "error", "-nostdin", "-y", *args],
        input=data, stdout=subprocess.PIPE, check=True,
    ).stdout


def encode(data, width, height, path):
    ffmpeg("-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", f"{width}x{height}",
           "-r", "5", "-i", "pipe:0", "-c:v", "libx264", "-profile:v", "high",
           "-qp", "20", "-x264-params", PARAMS, "-f", "h264", path, data=data)


def decode(path):
    return ffmpeg("-threads", "1", "-i", path, "-pix_fmt", "yuv420p",
                  "-f", "rawvideo", "pipe:1")


def idr_source(width, height, bias, amplitude):
    return bytes(
        base + bias + (amplitude if y % 4 < 2 and (x // 4 + y // 4) % 3 == 0 else 0)
        for base, scale in ((100, 1), (127, 2), (130, 2))
        for y in range(height // scale) for x in range(width // scale)
    )


def motion_source(reference, width, height):
    # Shift along the shared-edge axis by two luma pixels, extending the edge.
    # Alternating columns give both luma and chroma nonzero AC after prediction.
    target = bytearray()
    offset = 0
    for scale in (1, 2, 2):
        w, h = width // scale, height // scale
        dx = 2 // scale if width == 32 else 0
        dy = 2 // scale if height == 32 else 0
        for y in range(h):
            for x in range(w):
                source = offset + min(h - 1, y + dy) * w + min(w - 1, x + dx)
                delta = (5 if x % 2 else -5) if (x // 4 + y // 4) % 3 != 2 else 0
                target.append(reference[source] + delta)
        offset += w * h
    return bytes(target)


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "encoded.h264"
        for name, width, height, bias, amplitude, motion in CASES:
            first = idr_source(width, height, bias, amplitude)
            encode(first, width, height, path)
            idr = decode(path)
            assert len(idr) == len(first)
            second = motion_source(idr, width, height) if motion else idr
            encode(first + second, width, height, path)
            native = decode(path)
            assert len(native) == 2 * len(idr) and native[:len(idr)] == idr
            assert (native[len(idr):] != idr) == motion
            units = [nal for nal in re.split(b"\x00\x00(?:\x00)?\x01", path.read_bytes())[1:]
                     if nal and nal[0] & 31 in (1, 5, 7, 8)]
            assert [nal[0] & 31 for nal in units] == [7, 8, 5, 1]
            assert hashlib.sha256(units[2]).hexdigest() == IDR_HASHES[width, height]

            # Preserve both native slices. Append a P2 referencing P1 with one
            # or two skip flags, terminate=1, the RBSP stop and zero alignment.
            skip = bytes.fromhex("fec0" if width * height == 256 else "fe60")
            if not motion:
                assert units[3] == bytes.fromhex("419a235f") + skip
            units.append(bytes.fromhex("419a435f") + skip)
            path.write_bytes(b"".join(b"\x00\x00\x00\x01" + nal for nal in units))
            video = dest / (name + ".mp4")
            ffmpeg("-framerate", "5", "-f", "h264", "-i", path, "-c:v", "copy",
                   "-bsf:v", "filter_units=remove_types=6|7|8|9", "-movflags",
                   "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0", video)
            expected = decode(video)
            assert expected == native + native[len(idr):]
            (dest / (name + ".yuv")).write_bytes(expected)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
