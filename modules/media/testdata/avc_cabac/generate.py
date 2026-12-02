"""Generate synthetic libx264 P/B CABAC slice data and verify its bin oracle."""

import argparse
from pathlib import Path
import re
import subprocess


PARAMS = (
    "threads=1:bframes=2:b-adapt=0:b-pyramid=0:ref=1:keyint=100:scenecut=0:"
    "cabac=1:8x8dct=1:weightp=0:weightb=0:ipratio=1:pbratio=1:aud=1"
)


def ffmpeg(*args, loglevel="error"):
    return subprocess.run(
        ["ffmpeg", "-nostdin", "-loglevel", loglevel, "-y", *args],
        capture_output=True, check=True,
    )


def check_headers(video):
    trace = ffmpeg(
        "-i", video, "-c:v", "copy", "-bsf:v", "trace_headers", "-f", "null", "-",
        loglevel="info",
    ).stderr.decode()
    # Position, field name, coded bits and interpreted value from trace_headers.
    field = re.compile(r"\]\s+(\d+)\s+(\w+)\s+([01]+)\s+=\s+(-?\d+)")
    header = {name: int(value) for _, name, _, value in field.findall(trace.split("Slice Header")[0])}
    if (header["profile_idc"], header["entropy_coding_mode_flag"], header["pic_init_qp_minus26"]) != (
        100, 1, -2,
    ):
        raise RuntimeError("expected High CABAC with PicInitQPY 24")
    slices = trace.split("Slice Header")[1:]
    if len(slices) != 4:
        raise RuntimeError("expected IDR, P, B, B in decode order")
    extents = []
    for expected_type, trace_slice in zip((0, 1, 1), slices[1:]):
        fields = {name: (int(pos), bits, int(value))
                  for pos, name, bits, value in field.findall(trace_slice)}
        if (fields["slice_type"][2] % 5 != expected_type or
                fields["cabac_init_idc"][2] != 0 or fields["slice_qp_delta"][2] != 0):
            raise RuntimeError("unexpected slice type, CABAC model or QPY")
        pos, bits, _ = fields["slice_beta_offset_div2"]
        extents.append(pos + len(bits) - 8)  # Omit the NAL header byte.
    return extents


def check_bins(nal, header_end, context_pair, expected, expected_padding):
    # These three slices have no emulation-prevention bytes.
    bits = "".join(f"{byte:08b}" for byte in nal[1:])
    start = (header_end + 7) // 8 * 8
    if bits[header_end:start] != "1" * (start - header_end):
        raise RuntimeError("unexpected CABAC alignment")
    offset = int(bits[start:start + 9], 2)
    m, n = context_pair
    pre = max(1, min(126, m * 24 // 16 + n))
    state, mps = (pre - 64, 1) if pre >= 64 else (63 - pre, 0)
    # Table 9-44 column 3, only the rows touched by this fixture.
    remaining = 510 - {3: 205, 27: 59}[state]
    if (state, mps, offset, remaining) != expected or not 256 <= remaining <= 510:
        raise RuntimeError("unexpected initial state or MPS range")
    # The decoded skip bin is MPS=1. Terminate=1 follows at equality, and
    # the ninth arithmetic bit is also the RBSP stop bit.
    padding = bits[start + 9:]
    if offset != remaining - 2 or bits[start + 8] != "1" or padding != expected_padding:
        raise RuntimeError("unexpected CABAC termination or padding")
    print(f"state={state}, MPS={mps}, offset={offset}, range after skip={remaining}, padding={padding}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    target = parser.parse_args().directory
    target.mkdir(parents=True, exist_ok=True)
    video = target / "cabac.mp4"
    ffmpeg(
        "-f", "lavfi", "-i", "color=c=gray:s=16x16:r=5", "-frames:v", "4",
        "-c:v", "libx264", "-profile:v", "high", "-qp", "24", "-x264-params", PARAMS,
        "-bsf:v", "filter_units=remove_types=6|9",
        "-movflags", "empty_moov+default_base_moof+frag_every_frame", video,
    )
    extents = check_headers(video)
    annex_b = ffmpeg("-i", video, "-c:v", "copy", "-bsf:v", "h264_mp4toannexb",
                     "-f", "h264", "pipe:1").stdout
    nals = [unit for unit in re.split(b"\x00\x00(?:\x00)?\x01", annex_b)[1:]
            if unit and unit[0] & 31 == 1]
    if extents != [24, 25, 25] or [nal.hex() for nal in nals] != [
        "419a261f9780", "019e428fffe081", "019e448fffe080",
    ]:
        raise RuntimeError("encoder output differs from the pinned P/B bin vector")
    p = ((23, 33), (3, 1, 303, 305))
    b = ((18, 64), (27, 1, 449, 451))
    for nal, extent, (pair, expected), padding in zip(
        nals, extents, (p, b, b), ("0000000", "0000001", "0000000"),
    ):
        check_bins(nal, extent, pair, expected, padding)


if __name__ == "__main__":
    main()
