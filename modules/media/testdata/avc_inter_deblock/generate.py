"""Generate synthetic, deblocked Baseline I/P/P sequences and offline references."""

import argparse
import hashlib
from pathlib import Path
import re
from runpy import run_path
import tempfile


TESTDATA = Path(__file__).resolve().parent.parent
RESIDUAL = run_path(str(TESTDATA / "avc_inter_residual" / "generate.py"))
MOTION = run_path(str(TESTDATA / "avc_inter" / "generate.py"))


def p1_filter_disabled(video):
    annex_b = RESIDUAL["ffmpeg"](
        "-i", video, "-c:v", "copy", "-bsf:v", "h264_mp4toannexb", "-f", "h264", "pipe:1",
    )
    nals = re.split(b"\x00\x00(?:\x00)?\x01", annex_b)[1:]
    first_p = next(nal for nal in nals if nal and nal[0] & 31 == 1)
    expected = "e7d49cfc5365f81cd71d0baba64cc54997dd39fa7f0ffc10839f486fb25f9088"
    container = video.read_bytes()
    if hashlib.sha256(first_p).hexdigest() != expected or container.count(first_p) != 1:
        raise RuntimeError("encoder output changed. Re-verify the first P slice header.")
    # trace_headers locates idc=0, alpha_div2=0, beta_div2=0 at bits 23..25
    # including the NAL header. Change 111 to ue(1)=010 in the original file.
    disabled = first_p[:2] + bytes((first_p[2] & 0xFE, (first_p[3] & 0x3F) | 0x80)) + first_p[4:]
    return container.replace(first_p, disabled, 1)


def residual_sequence(stream, target):
    params = RESIDUAL["PARAMS"].replace("no-deblock=1", "deblock=0,0")
    encode, decode, mux = (RESIDUAL[name] for name in ("encode", "decode", "mux"))
    first, second = RESIDUAL["pictures"]()
    size = len(first)
    encode(first + second, stream, params=params)
    # Asking for the filtered second picture admits an all-skip third picture.
    encode(first + second + decode(stream)[size:], stream, params=params)
    video = target / "residual.mp4"
    mux(stream, video)
    reference = decode(video)
    control = target / "control.mp4"
    control.write_bytes(p1_filter_disabled(video))
    unfiltered = decode(control)
    if (len(reference) != 3 * size or len(unfiltered) != 3 * size or
            reference[:size] != unfiltered[:size] or
            reference[size:2 * size] != reference[2 * size:] or
            unfiltered[size:2 * size] != unfiltered[2 * size:]):
        raise RuntimeError("expected the same IDR and an exact P1 copy in each P2")
    planes = ((0, 1024), (1024, 1280), (1280, 1536))
    changes = tuple(
        sum(a != b for a, b in zip(reference[size + lo:size + hi], unfiltered[size + lo:size + hi]))
        for lo, hi in planes
    )
    if changes != (63, 2, 2):
        raise RuntimeError(f"unexpected P1 changes: {changes}")
    (target / "residual.yuv").write_bytes(reference)
    (target / "control.yuv").write_bytes(unfiltered)


def motion_sequence(stream, target):
    width, height = MOTION["WIDTH"], MOTION["HEIGHT"]
    params = RESIDUAL["PARAMS"].replace("no-deblock=1", "deblock=6,6") + ":merange=32"
    encode, decode, mux = (RESIDUAL[name] for name in ("encode", "decode", "mux"))
    first = bytes(
        30 + (x * (2 if divisor == 1 else 4) + y // 4) % 190
        for divisor in (1, 2, 2)
        for y in range(height // divisor)
        for x in range(width // divisor)
    )
    encode(first, stream, width, height, 16, params)
    second = MOTION["move"](decode(stream))
    encode(first + second, stream, width, height, 16, params)
    third = MOTION["move"](decode(stream)[len(first):])
    encode(first + second + third, stream, width, height, 16, params)
    video = target / "motion.mp4"
    mux(stream, video)
    reference = decode(video)
    if len(reference) != 3 * len(first):
        raise RuntimeError("expected three pictures in the motion sequence")
    (target / "motion.yuv").write_bytes(reference)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    target = parser.parse_args().directory
    target.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        stream = Path(tmp) / "coded.h264"
        residual_sequence(stream, target)
        motion_sequence(stream, target)


if __name__ == "__main__":
    main()
