"""Generate synthetic residual-bearing Baseline P pictures and an offline oracle."""

import argparse
import hashlib
from pathlib import Path
import re
import subprocess
import tempfile

WIDTH, HEIGHT = 64, 16
COLORS = (96, 128, 160)
PARAMS = (
    "ref=1:bframes=0:cabac=0:weightp=0:no-deblock=1:keyint=100:scenecut=0:"
    "partitions=none:subme=0:me=dia:threads=1:aud=1:ipratio=1"
)


def ffmpeg(*args, raw=None):
    return subprocess.run(
        ["ffmpeg", "-nostdin", "-loglevel", "error", "-y", *args],
        input=raw, stdout=subprocess.PIPE, check=True,
    ).stdout


def encode(data, dest, width=WIDTH, height=HEIGHT, qp=22, params=PARAMS):
    ffmpeg(
        "-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", f"{width}x{height}", "-r", "5",
        "-i", "pipe:0", "-c:v", "libx264", "-profile:v", "baseline", "-qp", str(qp),
        "-x264-params", params, "-f", "h264", dest, raw=data,
    )


def decode(src):
    return ffmpeg("-i", src, "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")


def pictures():
    first, second = bytearray(), bytearray()
    for divisor, shade in zip((1, 2, 2), COLORS):
        for y in range(HEIGHT // divisor):
            for x in range(WIDTH // divisor):
                first.append(shade)
                macroblock = x * divisor // 16
                active = macroblock != 0 and x % 8 < 4 and y % 8 < 4
                delta = 5 if (x + y + x * y) % 7 < 3 else -5
                if macroblock % 2:
                    delta = -delta
                second.append(shade + (delta if active else 0))
    return first, second


def mux(stream, video):
    ffmpeg(
        "-framerate", "5", "-f", "h264", "-i", stream, "-c:v", "copy",
        "-bsf:v", "filter_units=remove_types=6|7|8|9",
        "-movflags", "empty_moov+default_base_moof+frag_every_frame",
        "-use_editlist", "0", video,
    )


def qp_variant(base, stream, video):
    annex_b = ffmpeg("-i", base, "-c:v", "copy", "-bsf:v", "h264_mp4toannexb",
                     "-f", "h264", "pipe:1")
    nals = re.split(b"\x00\x00(?:\x00)?\x01", annex_b)[1:]
    first_p = next(i for i, nal in enumerate(nals) if nal and nal[0] & 31 == 1)
    nal = nals[first_p]
    expected = "621df958e5710ee897c5992df832b43dbd6465698b1404813acf5089d16a6d60"
    if hashlib.sha256(nal).hexdigest() != expected:
        raise RuntimeError("libx264 output changed. Re-verify the QP field offsets before editing.")
    raw = nal[1:].replace(b"\x00\x00\x03", b"\x00\x00")
    bits = "".join(f"{value:08b}" for value in raw).rstrip("0")  # Keep the stop bit.
    # The three deltas in this exact P RBSP were all zero. Edit in reverse.
    for offset, delta in ((267, -26), (131, 12), (31, 25)):
        code = f"{2 * abs(delta) - int(delta > 0) + 1:b}"
        bits = bits[:offset] + "0" * (len(code) - 1) + code + bits[offset + 1:]

    bits += "0" * (-len(bits) % 8)
    escaped = bytearray(nal[:1])
    for offset in range(0, len(bits), 8):
        value = int(bits[offset:offset + 8], 2)
        if escaped[-2:] == b"\x00\x00" and value <= 3:
            escaped.append(3)
        escaped.append(value)
    nals[first_p] = bytes(escaped)
    stream.write_bytes(b"".join(b"\x00\x00\x00\x01" + unit for unit in nals))
    mux(stream, video)


def textured_sequence(stream, video):
    # Two macroblock rows with dense 4x4 residuals and a skip column.
    width, height = 64, 32
    params = PARAMS.replace("aud=1:ipratio=1", "aud=1") + ":merange=4"
    first = bytes(
        36 + (29 * x + 11 * y + 7 * x * y + 23 * plane) % 176
        for plane, divisor in enumerate((1, 2, 2))
        for y in range(height // divisor)
        for x in range(width // divisor)
    )

    def perturb(reference, frame):
        result = bytearray()
        for plane, divisor in enumerate((1, 2, 2)):
            edge = 16 // divisor
            for y in range(height // divisor):
                for x in range(width // divisor):
                    mb = x // edge + y // edge * (width // 16)
                    delta = 0 if mb in (1, 5) else (73*x + 53*y + 17*x*y + 37*plane + 31*frame) % 15 - 7
                    sample = reference[len(result)] + delta + (2 if mb == 2 else 0)
                    result.append(max(0, min(255, sample)))
        return result

    encode(first, stream, width, height, 12, params)
    second = perturb(decode(stream), 1)
    third = perturb(second, 2)
    encode(first + second + third, stream, width, height, 12, params)
    mux(stream, video)
    return decode(video)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    dest = parser.parse_args().directory
    dest.mkdir(parents=True, exist_ok=True)
    first, second = pictures()
    with tempfile.TemporaryDirectory() as tmp:
        stream = Path(tmp) / "coded.h264"
        encode(first + second, stream)
        reconstructed = decode(stream)
        # The third picture is the exact reconstructed second picture. It can
        # therefore be carried by P-skip from the residual-bearing reference.
        encode(first + second + reconstructed[len(first):], stream)
        video = dest / "residual.mp4"
        mux(stream, video)
        reference = decode(video)
        size = len(first)
        if (len(reference) != 3 * size or reference[:size] != first
                or reference[size:2 * size] != reference[2 * size:]):
            raise RuntimeError("encoder output did not preserve the required reference sequence")
        for offset, length in ((0, 1024), (1024, 256), (1280, 256)):
            if reference[offset:offset + length] == reference[size + offset:size + offset + length]:
                raise RuntimeError("expected nonzero residual in every plane")
        (dest / "residual.yuv").write_bytes(reference)

        variant = dest / "qp.mp4"
        qp_variant(video, stream, variant)
        adjusted = decode(variant)
        if (len(adjusted) != 3 * size or adjusted[:size] != first
                or adjusted[size:2 * size] == reference[size:2 * size]
                or adjusted[size:2 * size] != adjusted[2 * size:]):
            raise RuntimeError("expected QP changes to affect P1 and propagate to P2")
        (dest / "qp.yuv").write_bytes(adjusted)
        texture = textured_sequence(stream, dest / "texture.mp4")
        if len(texture) != 3 * 64 * 32 * 3 // 2:
            raise RuntimeError("expected three textured pictures")
        (dest / "texture.yuv").write_bytes(texture)


if __name__ == "__main__":
    main()
