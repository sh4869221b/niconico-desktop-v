"""Generate strict High CABAC IDR/P/P fixtures and independent FFmpeg pixels."""

import argparse
import hashlib
from pathlib import Path
import re
import subprocess
import tempfile


PARAMS = (
    "threads=1:ref=1:bframes=0:cabac=1:8x8dct=1:partitions=none:"
    "weightp=0:no-deblock=1:keyint=90:scenecut=0:ipratio=1"
)
CASES = (
    ("cabac_p", 2, 12, False, "419a235f54c2ce1ff73ff0"),
    ("cabac_p_ac", 2, 12, True, "419a235f54c2d862c47f04f5239f5b13fffe"),
    ("cabac_p_level_escape", 2, 34, False, "419a235f54c2ce1fffc6dfff80"),
    ("cabac_p_mv_escape", 4, -12, False, "419a235f52f92edffd1bf8"),
)


def ue(value):
    word = f"{value + 1:b}"
    return "0" * (len(word) - 1) + word


def packed(bits):
    bits += "0" * (-len(bits) % 8)
    return bytes(int(bits[i:i + 8], 2) for i in range(0, len(bits), 8))


def nal(header, rbsp):
    ebsp = bytearray([header])
    for byte in rbsp:
        if ebsp[-2:] == b"\x00\x00" and byte <= 3:
            ebsp.append(3)
        ebsp.append(byte)
    return bytes(ebsp)


def ffmpeg(*args, raw=None):
    return subprocess.run(
        ["ffmpeg", "-y", "-loglevel", "error", "-nostdin", *args],
        input=raw, capture_output=True, check=True,
    ).stdout


def encode(raw, path):
    ffmpeg(
        "-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", "16x16", "-r", "5", "-i", "pipe:0",
        "-c:v", "libx264", "-profile:v", "high", "-qp", "20", "-x264-params", PARAMS,
        "-f", "h264", path, raw=raw,
    )


def decode(path):
    return ffmpeg("-threads", "1", "-i", path, "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")


def pcm_idr(reference):
    # One MB, I slice, PPS 0, frame_num=0, idr_pic_id=0, short-term, QPY=20,
    # deblocking disabled. CABAC alignment uses ones.
    header = ue(0) + ue(2) + ue(0) + "0000" + ue(0) + "00" + ue(0) + ue(1)
    header_bytes = packed(header + "1" * (-len(header) % 8))
    # ctxIdx=3, QPY=20 gives pre=10, state=53, MPS=0. Offset 509 selects
    # the 15-wide LPS. Five refill ones give range 480 and offset 479.
    # The terminating bin signals I_PCM, followed by two alignment zeros.
    enter_pcm = packed(f"{509:09b}" + "11111" + "00")
    # Restart after PCM. Offset 509 gives end_of_slice=1, then seven zeros.
    return nal(0x65, header_bytes + enter_pcm + reference + packed(f"{509:09b}"))


def move_frame(reference, shift, perturbation, varied):
    second = bytearray()
    offset = 0
    for plane, size in enumerate((16, 8, 8)):
        dx = shift if plane == 0 else shift // 2
        for y in range(size):
            for x in range(size):
                delta = 0
                if plane == 0 and x < 4 and y < 4:
                    delta = perturbation
                    if varied and (x * y + x + y) % 3 == 0:
                        delta *= -2
                second.append(reference[offset + y * size + min(size - 1, x + dx)] + delta)
        offset += size * size
    return second


def write_sequence(stream, target, source, reference, case):
    name, shift, perturbation, varied, expected_p1 = case
    second = move_frame(reference, shift, perturbation, varied)
    encode(source + second, stream)
    p1 = decode(stream)[384:]
    encode(source + second + p1, stream)
    native_pixels = decode(stream)
    if len(p1) != 384 or native_pixels != reference + p1 + p1:
        raise RuntimeError("unexpected native x264 reconstruction")
    units = [unit for unit in re.split(b"\x00\x00(?:\x00)?\x01", stream.read_bytes())[1:]
             if unit and unit[0] & 31 in (1, 5, 7, 8)]
    sps, pps, _, native_p1, native_p2 = units
    if native_p1.hex() != expected_p1 or native_p2.hex() != "419a435ffec1":
        raise RuntimeError("encoder output changed from the independently traced slices")

    # Keep native P1 byte-for-byte. Author P2's CABAC payload using offset 509,
    # one refill bit 1 for its skip LPS, then six zero alignment bits.
    # Native P2's payload FE C1 is retained as an exact negative in the V test.
    p2 = native_p2[:4] + packed(f"{509:09b}" + "1")
    stream.write_bytes(b"".join(b"\x00\x00\x00\x01" + unit for unit in
                               (sps, pps, pcm_idr(reference), native_p1, p2)))
    video = target / f"{name}.mp4"
    ffmpeg(
        "-framerate", "5", "-f", "h264", "-i", stream, "-c:v", "copy",
        "-bsf:v", "filter_units=remove_types=7|8|9",
        "-movflags", "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0", video,
    )
    if decode(video) != native_pixels:
        raise RuntimeError("authored sequence disagrees with the native FFmpeg oracle")
    (target / f"{name}.yuv").write_bytes(native_pixels)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    target = parser.parse_args().directory
    target.mkdir(parents=True, exist_ok=True)
    source = bytes(
        40 + (x * 9 + y * 3 + x * y % 33 + plane * 23) % 155
        for plane, size in enumerate((16, 8, 8))
        for y in range(size)
        for x in range(size)
    )
    with tempfile.TemporaryDirectory() as tmp:
        stream = Path(tmp) / "native.264"
        encode(source, stream)
        reference = decode(stream)
        if hashlib.sha256(reference).hexdigest() != (
            "c4b2745df4fdbd3ebb1f9f9458cca23cf0406a4b52e1499f427a3f2af9c71feb"
        ):
            raise RuntimeError("encoder output changed the I_PCM reference")
        for case in CASES:
            write_sequence(stream, target, source, reference, case)


if __name__ == "__main__":
    main()
