"""Generate native x264 MP4 access units and offline FFmpeg pixel references."""

import argparse
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import decode, ffmpeg


PARAMS = ("threads=1:ref=1:bframes=0:cabac=1:cabac-idc=0:8x8dct=1:"
          "partitions=i4x4,i8x8,p8x8,p4x4:weightp=0:deblock=0,0:"
          "keyint=90:scenecut=0:ipratio=1:aud=0")


REFERENCE_B_PARAMS = ("threads=1:ref=1:bframes=2:b-adapt=0:b-pyramid=normal:weightp=0:"
                      "weightb=0:keyint=90:scenecut=0:partitions=none:direct=spatial")


def write_shifted_l0_control(video):
    annex_b = ffmpeg("-i", video, "-c:v", "copy", "-bsf:v", "h264_mp4toannexb",
                     "-f", "h264", "pipe:1")
    units = [nal for nal in re.split(b"\x00\x00(?:\x00)?\x01", annex_b) if nal]
    slices = [i for i, nal in enumerate(units) if (nal[0] & 31) in (1, 5)]
    assert len(slices) == 8
    index = slices[3]
    nal = units[index]
    rbsp = bytes([nal[0]]) + nal[1:].replace(b"\x00\x00\x03", b"\x00\x00")
    bits = "".join(f"{byte:08b}" for byte in rbsp)
    # Exchange the last two distance codewords without changing their combined
    # length. Slot 1 now selects the IDR. Weights and CABAC payload are unchanged.
    assert bits[27:46] == "1110000100001100100"
    changed = bits[:30] + bits[40:41] + bits[39:40] + bits[30:39] + bits[41:]
    assert len(changed) == len(bits) and changed[46:] == bits[46:]
    escaped = bytearray([nal[0]])
    zeros = 0
    for start in range(8, len(changed), 8):
        byte = int(changed[start:start + 8], 2)
        if zeros == 2 and byte <= 3:
            escaped.append(3)
            zeros = 0
        escaped.append(byte)
        zeros = zeros + 1 if byte == 0 else 0

    units[index] = escaped
    prefix = b"".join(b"\x00\x00\x00\x01" + unit for unit in units[:slices[4]])
    base = video.with_name(video.stem + "_l0_control")
    base.with_suffix(".nal").write_bytes(escaped)
    for suffix, size, options in ((".yuv", 345600, ()),
                                  ("_coded.yuv", 353280, ("-apply_cropping", "0"))):
        pixels = ffmpeg("-threads", "1", *options, "-f", "h264", "-i", "pipe:0",
                        "-pix_fmt", "yuv420p", "-fps_mode", "passthrough",
                        "-f", "rawvideo", "pipe:1", data=prefix)
        assert len(pixels) == 4 * size
        base.with_name(base.name + suffix).write_bytes(pixels[-size:])


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    test_pattern = "testsrc2=s=640x360:r=30"
    for name, count, source, settings in (
        ("native_sei", 2, test_pattern, ("-preset", "veryfast", "-qp", "18", "-x264-params",
                                        PARAMS, "-use_editlist", "0")),
        ("default_x264", 3, test_pattern, ()),
        ("default_x264_four", 4, test_pattern, ()),
        ("default_x264_shifted", 8, test_pattern + ",trim=start_frame=6,setpts=PTS-STARTPTS", ()),
        ("reference_b", 4, test_pattern + ",trim=start_frame=48,setpts=PTS-STARTPTS",
         ("-preset", "veryfast", "-qp", "18", "-x264-params", REFERENCE_B_PARAMS)),
    ):
        video = dest / (name + ".mp4")
        # Direct MP4 output retains the native SEI and complete VCL packets.
        ffmpeg("-f", "lavfi", "-i", source, "-frames:v", str(count),
               "-pix_fmt", "yuv420p", "-c:v", "libx264", "-profile:v", "high", *settings,
               "-f", "mp4", "-movflags", "empty_moov+default_base_moof+frag_every_frame", video)
        visible = decode(video)
        coded = ffmpeg("-threads", "1", "-apply_cropping", "0", "-i", video,
                       "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
        assert len(visible) == count * 345600 and len(coded) == count * 353280
        (dest / (name + ".yuv")).write_bytes(visible)
        (dest / (name + "_coded.yuv")).write_bytes(coded)
        if name == "default_x264_shifted":
            write_shifted_l0_control(video)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
