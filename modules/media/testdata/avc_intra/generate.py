"""Regenerate synthetic AVC test vectors with FFmpeg and libx264, offline only."""

import argparse
from pathlib import Path
import subprocess

CASES = (
    ("half", 16, 16, 24),
    ("gradient", 32, 32, 36),
    ("hard", 32, 32, 18),
    ("hard", 64, 48, 42),
    ("gradient", 32, 32, 24),
    ("directions", 96, 96, 24),
    ("deblock", 32, 32, 24),
)


def planar(width, height, planes):
    return bytes(
        plane(x, y)
        for divisor, plane in zip((1, 2, 2), planes)
        for y in range(height // divisor)
        for x in range(width // divisor)
    )


def image(pattern, width, height):
    if pattern == "directions":
        # Changes direction at each macroblock to exercise varied Intra_4x4 modes.
        dx = (1, 2, 0, -1, -2, 1, 3, 2, -3)
        dy = (0, 1, 1, 2, 1, 3, -2, 3, -1)
        luma = bytes(
            32 + ((x * dx[k] + y * dy[k]) // 2 % 21) * 8
            for y in range(height)
            for x in range(width)
            for k in [((x // 16) + (width // 16) * (y // 16)) % len(dx)]
        )
        return luma + bytes([100, 132]) * (width * height // 4)
    if pattern == "half":
        planes = (
            lambda x, y: 129 if x < width // 2 else 127,
            lambda x, y: 128,
            lambda x, y: 128,
        )
    elif pattern in ("gradient", "deblock"):
        planes = (
            lambda x, y: 80 + 2 * x + y,
            lambda x, y: 90 + x + 2 * y,
            lambda x, y: 140 + x - y,
        )
    else:
        planes = (
            lambda x, y: (36, 109, 193, 222)[((x // 2) ^ (y // 3)) % 4],
            lambda x, y: (32, 87, 146, 223)[((y // 2) ^ (x // 3)) % 4],
            lambda x, y: (36, 79, 144, 208)[(x + y) % 4],
        )
    return planar(width, height, planes)


def ffmpeg(*args, **kwargs):
    subprocess.run(
        ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y", *args],
        check=True,
        **kwargs,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    target = parser.parse_args().directory.resolve()
    target.mkdir(parents=True, exist_ok=True)
    for case in CASES:
        pattern, width, height, qp = case
        stem = f"{pattern}-{width}x{height}-{qp}"
        video = target / (stem + ".mp4")
        params = "ipratio=1:keyint=1:scenecut=0"
        if pattern != "deblock":
            params += ":no-deblock=1"
        if pattern != "directions":
            params += ":partitions=none"
        params += ":threads=1"
        ffmpeg(
            "-f", "rawvideo", "-pixel_format", "yuv420p",
            "-video_size", f"{width}x{height}", "-framerate", "1", "-i", "pipe:0",
            "-frames:v", "1", "-c:v", "libx264", "-profile:v", "baseline",
            "-qp", str(qp), "-x264-params", params,
            "-bsf:v", "filter_units=remove_types=6",
            "-movflags", "empty_moov+default_base_moof", "-use_editlist", "0",
            "-f", "mp4", video, input=image(pattern, width, height),
        )
        if pattern != "deblock":
            ffmpeg(
                "-i", video, "-frames:v", "1", "-pix_fmt", "yuv420p",
                "-f", "rawvideo", target / (stem + ".yuv"),
            )


if __name__ == "__main__":
    main()
