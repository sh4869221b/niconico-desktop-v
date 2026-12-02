"""Generate conformant 16x16 AVC interpolation vectors and an offline YUV oracle."""

import argparse
from pathlib import Path
import subprocess
import tempfile

FRAME_SIZE = 384  # 16x16 Y, 8x8 Cb and Cr.
VECTORS = [(x, y) for y in range(-4, 4) for x in range(-4, 4)] + [
    (-19, 23), (33, -35), (-70, -80), (70, 80),
]


def ue(value):
    code = f"{value + 1:b}"
    return "0" * (len(code) - 1) + code


def se(value):
    return ue(-2 * value if value <= 0 else 2 * value - 1)


def pack(aligned):
    return int(aligned, 2).to_bytes(len(aligned) // 8, "big")


def trailing(bits):
    aligned = bits + "1"
    return pack(aligned + "0" * (-len(aligned) % 8))


def nal(header, rbsp):
    out = bytearray([header])
    zeroes = 0
    for byte in rbsp:
        if zeroes == 2 and byte <= 3:
            out.append(3)
            zeroes = 0
        out.append(byte)
        zeroes = zeroes + 1 if byte == 0 else 0
    return bytes(out)


def sps(restricted=False):
    # Baseline level 1 with POC type 2, one reference, progressive 16x16.
    fields = ue(0) + ue(0) + ue(2) + ue(1) + "0" + ue(0) + ue(0) + "1101"
    # Signal no coded-size limit for the one-block I_PCM picture. The
    # restricted variant forbids outside taps and allows quarter-unit MVs [-8,7].
    allow_edges, log_mv = ("0", 3) if restricted else ("1", 15)
    fields += "0" * 8 + "1" + allow_edges + ue(0) * 2 + ue(log_mv) * 2 + ue(0) + ue(1)
    return nal(0x67, bytes([66, 0xc0, 10]) + trailing(fields))


def avcc(sequence, picture):
    return (
        bytes([1]) + sequence[1:4] + b"\xff\xe1" + len(sequence).to_bytes(2, "big")
        + sequence + b"\x01" + len(picture).to_bytes(2, "big") + picture
    )


def idr(pixels):
    # Frame 0, no QP delta, deblocking disabled, one I_PCM macroblock.
    header = ue(0) + ue(2) + ue(0) + "0000" + ue(0) + "00" + se(0) + ue(1) + ue(25)
    return nal(0x65, pack(header + "0" * (-len(header) % 8)) + pixels + b"\x80")


def predicted(x, y):
    # Frame 1, one P_L0_16x16, implicit list-0 reference and coded block pattern 0.
    fields = ue(0) * 3 + "0001" + "000" + se(0) + ue(1) + ue(0) * 2
    return nal(0x41, trailing(fields + se(x) + se(y) + ue(0)))


def ffmpeg(*args, capture=False):
    return subprocess.run(
        ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y", *args],
        stdout=subprocess.PIPE if capture else None, check=True,
    ).stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    dest = parser.parse_args().directory
    dest.mkdir(parents=True, exist_ok=True)
    seq = sps()
    pps = nal(0x68, trailing(ue(0) * 2 + "00" + ue(0) * 3 + "000" + se(0) * 3 + "100"))
    pixels = bytes(
        (17 * x * x + 31 * y + 13 * x * y + 57 * plane) % 256
        for plane, size in enumerate((16, 8, 8))
        for y in range(size)
        for x in range(size)
    )
    reference = idr(pixels)
    with tempfile.TemporaryDirectory() as tmp:
        annex_b = Path(tmp) / "phases.h264"
        annex_b.write_bytes(b"".join(
            b"\x00\x00\x00\x01" + unit
            for x, y in VECTORS
            for unit in (seq, pps, reference, predicted(x, y))
        ))
        raw = ffmpeg(
            "-threads", "1", "-f", "h264", "-i", annex_b,
            "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1", capture=True,
        )
        if len(raw) != len(VECTORS) * 2 * FRAME_SIZE:
            raise RuntimeError("unexpected number of decoded pictures")
        for offset in range(0, len(raw), 2 * FRAME_SIZE):
            if raw[offset:offset + FRAME_SIZE] != pixels:
                raise RuntimeError("I_PCM did not match the authored reference")
        (dest / "phases.yuv").write_bytes(b"".join(
            raw[offset + FRAME_SIZE:offset + 2 * FRAME_SIZE]
            for offset in range(0, len(raw), 2 * FRAME_SIZE)
        ))
        ffmpeg(
            "-framerate", "5", "-f", "h264", "-i", annex_b, "-c:v", "copy",
            "-bsf:v", "filter_units=remove_types=6|7|8|9",
            "-movflags", "empty_moov+default_base_moof+frag_keyframe",
            "-use_editlist", "0", dest / "phases.mp4",
        )
    (dest / "restricted.avcc").write_bytes(avcc(sps(restricted=True), pps))


if __name__ == "__main__":
    main()
