"""Generate Baseline I/P/P partition fixtures with an offline FFmpeg oracle."""

import argparse
from pathlib import Path
from runpy import run_path
import tempfile


COMMON = run_path(str(Path(__file__).resolve().parent.parent / "avc_inter_residual" / "generate.py"))
encode, decode, mux = (COMMON[name] for name in ("encode", "decode", "mux"))
DIVISORS = (1, 2, 2)


def ue(value):
    word = f"{value + 1:b}"
    return "0" * (len(word) - 1) + word


def se(value):
    return ue(2 * abs(value) - int(value > 0))


def packed(bits, stop=False):
    bits += "1" if stop else ""
    bits += "0" * (-len(bits) % 8)
    return bytes(int(bits[i:i + 8], 2) for i in range(0, len(bits), 8))


def nal(header, rbsp):
    out = bytearray([header])
    for byte in rbsp:
        if out[-2:] == b"\x00\x00" and byte <= 3:
            out.append(3)
        out.append(byte)
    return bytes(out)


def ramp(predict):
    out = bytearray()
    for plane, divisor in enumerate(DIVISORS):
        width, height = 32 // divisor, 16 // divisor
        for y in range(height):
            for x in range(width):
                dx = 2 // divisor if predict and x < 16 // divisor and y >= 8 // divisor else 0
                dy = 2 // divisor if predict and 16 // divisor <= x < 24 // divisor else 0
                sx, sy = min(x + dx, width - 1), min(y + dy, height - 1)
                out.append(35 + plane * 18 + sx * divisor + sy * divisor)
    return bytes(out)


def pcm_idr():
    # One slice, two I_PCM macroblocks, deblocking explicitly disabled.
    header = ue(0) + ue(2) + ue(0) + "0000" + ue(0) + "00" + se(0) + ue(1)
    data = bytearray(packed(header + ue(25)))
    raw = ramp(False)
    for mb in range(2):
        if mb:
            data.extend(packed(ue(25)))
        offset = 0
        for divisor in DIVISORS:
            edge, stride = 16 // divisor, 32 // divisor
            for y in range(edge):
                row = offset + y * stride + mb * edge
                data.extend(raw[row:row + edge])
            offset += stride * edge
    return nal(0x65, bytes(data) + b"\x80")


def authored_sequence(stream, target):
    # Baseline level 1, one reference, POC type 2, flat scaling, QPY 32.
    sps = nal(0x67, bytes((66, 0xC0, 10)) +
              packed(ue(0) * 2 + ue(2) + ue(1) + "0" + ue(1) + ue(0) + "1100", True))
    pps = nal(0x68, packed(ue(0) * 2 + "00" + ue(0) * 3 + "000" +
                          se(6) + se(0) * 2 + "100", True))
    skip_header = ue(0) * 3 + "0010" + "000" + se(0) + ue(0) + se(0) * 2
    skip = nal(0x41, packed(skip_header + ue(2), True))
    # 16x8: top MV (0,0), bottom (8,0). 8x16: left (0,8), right (0,0).
    # Both macroblocks have one CBP, zero, after their two MVD pairs.
    horizontal = ue(0) + ue(1) + se(0) * 2 + se(8) + se(0) + ue(0)
    vertical = ue(0) + ue(2) + se(0) + se(8) + se(0) + se(-8) + ue(0)
    for name, enabled in (("partitions", True), ("control", False)):
        filter_fields = ue(0) + se(0) * 2 if enabled else ue(1)
        header = ue(0) * 3 + "0001" + "000" + se(0) + filter_fields
        p1 = nal(0x41, packed(header + horizontal + vertical, True))
        stream.write_bytes(b"".join(b"\x00\x00\x00\x01" + unit
                                   for unit in (sps, pps, pcm_idr(), p1, skip)))
        video = target / f"{name}.mp4"
        mux(stream, video)
        out = decode(video)
        if len(out) != 2304 or out[:768] != ramp(False) or out[768:1536] != out[1536:]:
            raise RuntimeError(f"unexpected sequence in {name}")
        if not enabled and out[768:1536] != ramp(True):
            raise RuntimeError("FFmpeg disagrees with the analytic predictor")
        (target / f"{name}.yuv").write_bytes(out)


def encoder_sequence(stream, target):
    width, height = 64, 32
    params = COMMON["PARAMS"].replace("no-deblock=1", "deblock=0,0")
    params = params.replace("partitions=none:subme=0:me=dia", "partitions=p8x8:subme=7:me=umh")
    first = bytes(
        24 + (x * 9 + y * 11 + x * y % 47 + plane * 53) % 200
        for plane, divisor in enumerate(DIVISORS)
        for y in range(height // divisor)
        for x in range(width // divisor)
    )
    encode(first, stream, width, height, 19, params)
    ref = decode(stream)
    second = bytearray()
    offset = 0
    for divisor in DIVISORS:
        w, h = width // divisor, height // divisor
        for y in range(h):
            for x in range(w):
                dx = 2 // divisor if x * divisor // 16 == 1 and y * divisor % 16 >= 8 else 0
                dy = 2 // divisor if x * divisor // 16 == 2 and x * divisor % 16 < 8 else 0
                second.append(ref[offset + min(h - 1, y + dy) * w + x + dx])
        offset += w * h
    encode(first + second, stream, width, height, 19, params)
    p1 = decode(stream)[len(first):]
    encode(first + second + p1, stream, width, height, 19, params)
    video = target / "encoder.mp4"
    mux(stream, video)
    out = decode(video)
    if len(out) != 3 * len(first) or out[2 * len(first):] != p1:
        raise RuntimeError("expected three pictures with P2 copying the reconstructed P1")
    (target / "encoder.yuv").write_bytes(out)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    target = parser.parse_args().directory
    target.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        stream = Path(tmp) / "source.h264"
        authored_sequence(stream, target)
        encoder_sequence(stream, target)


if __name__ == "__main__":
    main()
