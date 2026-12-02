"""Generate native High CABAC I16/P1 and strict skip P2 with a FFmpeg oracle."""

import argparse
from pathlib import Path
import re
import subprocess
import tempfile


PARAMS = (
    "threads=1:ref=1:bframes=0:cabac=1:8x8dct=1:partitions=none:weightp=0:"
    "no-deblock=1:keyint=90:scenecut=0:ipratio=1"
)
CASES = (
    ("luma_dc", (96, 128, 128), "658884affeedcfe0523737"),
    ("color_dc", (100, 109, 115), "658884affe841fc0a3bae46cb07aff"),
)


def ffmpeg(*args, data=None):
    return subprocess.run(
        ["ffmpeg", "-loglevel", "error", "-nostdin", "-y", *args],
        input=data, capture_output=True, check=True,
    ).stdout


def decode(path):
    return ffmpeg("-threads", "1", "-i", path, "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")


def solid(y, cb, cr):
    return bytes([y]) * 256 + bytes([cb]) * 64 + bytes([cr]) * 64


def generate(target):
    target.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        stream = Path(tmp) / "coded.h264"
        for name, (y, cb, cr), expected_idr in CASES:
            first = solid(y, cb, cr)
            later = solid(y, cb + 1, cr - 1)
            frames = first + later + later
            ffmpeg(
                "-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", "16x16", "-r", "5", "-i", "pipe:0",
                "-c:v", "libx264", "-profile:v", "high", "-qp", "20", "-x264-params", PARAMS,
                "-f", "h264", stream, data=frames,
            )
            native = decode(stream)
            if native != frames:
                raise RuntimeError("native FFmpeg reconstruction changed")
            units = [
                unit for unit in re.split(b"\x00\x00(?:\x00)?\x01", stream.read_bytes())[1:]
                if unit and unit[0] & 31 in (1, 5, 7, 8)
            ]
            if [unit.hex() for unit in units[2:]] != [
                expected_idr, "419a235f64866d9c", "419a435ffec1",
            ]:
                raise RuntimeError("encoder output changed from the independently traced slices")
            # Preserve the native compressed IDR and native chroma DC P1.
            # Author P2's payload from the skip arithmetic: offset 509, a
            # one-bit refill, then six zero alignment bits after the stop.
            skip = int(f"{509:09b}" + "1" + "000000", 2).to_bytes(2, "big")
            units[-1] = units[-1][:4] + skip
            stream.write_bytes(b"".join(b"\x00\x00\x00\x01" + unit for unit in units))
            video = target / f"{name}.mp4"
            ffmpeg(
                "-framerate", "5", "-f", "h264", "-i", stream, "-c:v", "copy",
                "-bsf:v", "filter_units=remove_types=6|7|8|9",
                "-movflags", "empty_moov+default_base_moof+frag_every_frame",
                "-use_editlist", "0", video,
            )
            if decode(video) != native:
                raise RuntimeError("strict sequence disagrees with the native FFmpeg oracle")
            (target / f"{name}.yuv").write_bytes(native)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
