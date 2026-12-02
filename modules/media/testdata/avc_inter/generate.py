"""Generate a moving, three-frame H.264 Baseline fMP4 and its YUV420p reference."""

import argparse
from pathlib import Path
import subprocess
import tempfile

WIDTH, HEIGHT = 96, 32
PARAMS = (
    "ref=1:bframes=0:cabac=0:weightp=0:no-deblock=1:keyint=100:scenecut=0:"
    "partitions=none:subme=0:me=dia:merange=32:threads=1:aud=1"
)


def ffmpeg(*args, raw=None, capture=False):
    return subprocess.run(
        ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y", *args],
        input=raw, capture_output=capture, check=True,
    ).stdout


def encode(raw, file, params):
    ffmpeg(
        "-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", f"{WIDTH}x{HEIGHT}",
        "-r", "5", "-i", "pipe:0", "-c:v", "libx264", "-profile:v", "baseline",
        "-qp", "16", "-x264-params", params, "-f", "h264", file, raw=raw,
    )


def decode(file):
    return ffmpeg(
        "-i", file, "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1", capture=True,
    )


def seed():
    return bytes(
        24 + min(210, (x * (2 if divisor == 1 else 4) + y // 8) % 213)
        for divisor in (1, 2, 2)
        for y in range(HEIGHT // divisor)
        for x in range(WIDTH // divisor)
    )


def move(reference):
    """Shift the right half by two luma samples while leaving the left still."""
    frame = bytearray()
    offset = 0
    for divisor in (1, 2, 2):
        width, height = WIDTH // divisor, HEIGHT // divisor
        for y in range(height):
            row = offset + y * width
            for x in range(width):
                source_x = x if x < width // 2 else x - 2 // divisor
                frame.append(reference[row + source_x])
        offset += width * height
    return bytes(frame)


def move_fractional(reference):
    """Move the right half by -5 quarter-luma samples, using the decoded reference."""
    frame = bytearray()
    offset = 0
    for divisor in (1, 2, 2):
        width, height = WIDTH // divisor, HEIGHT // divisor
        for y in range(height):
            row = reference[offset + y * width:offset + (y + 1) * width]

            def read(x):
                return row[max(0, min(width - 1, x))]

            for x in range(width):
                if x < width // 2:
                    frame.append(row[x])
                    continue

                # -5/4 = -2 + 3/4 luma samples; -5/8 = -1 + 3/8 chroma samples.
                if divisor == 1:
                    base = x - 2
                    coefficients = (1, -5, 20, 20, -5, 1)
                    total = sum(c * read(base + k - 2) for k, c in enumerate(coefficients))
                    half = max(0, min(255, (total + 16) // 32))
                    frame.append((half + read(base + 1) + 1) // 2)
                else:
                    frame.append((5 * read(x - 1) + 3 * read(x) + 4) // 8)
        offset += width * height
    return bytes(frame)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--fractional", action="store_true", help="generate the quarter-pel sequence")
    args = parser.parse_args()
    target = args.directory
    params = PARAMS.replace("subme=0:me=dia", "subme=7:me=umh") if args.fractional else PARAMS
    shift = move_fractional if args.fractional else move
    target.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        initial = Path(tmp) / "initial.h264"
        entire = Path(tmp) / "entire.h264"
        first = seed()
        encode(first, initial, params)

        # Use the reconstructed reference to avoid requesting quantization
        # error as a residual in the two P pictures.
        second = shift(decode(initial))
        third = shift(second)
        encode(first + second + third, entire, params)
        video = target / "motion.mp4"
        ffmpeg(
            "-framerate", "5", "-f", "h264", "-i", entire, "-c:v", "copy",
            "-bsf:v", "filter_units=remove_types=6|7|8|9",
            "-movflags", "empty_moov+default_base_moof+frag_every_frame",
            "-use_editlist", "0", video,
        )
        reference = decode(video)
        frame_size = WIDTH * HEIGHT * 3 // 2
        if len(reference) != 3 * frame_size or reference[frame_size:] != second + third:
            raise RuntimeError("encoder did not reproduce the two prescribed moves")
        (target / "motion.yuv").write_bytes(reference)


if __name__ == "__main__":
    main()
