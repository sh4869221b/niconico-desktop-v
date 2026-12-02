"""Generate native x264 weighted P fixtures and FFmpeg reference pixels offline."""

import argparse
from pathlib import Path
import re
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import decode, ffmpeg, vcl


WIDTH, HEIGHT = 640, 360
LUMA = WIDTH * HEIGHT
FRAME_BYTES = LUMA * 3 // 2
CODED_BYTES = WIDTH * 368 * 3 // 2
PARAMS = ("threads=1:ref=1:bframes=0:cabac=1:cabac-idc=0:8x8dct=1:"
          "partitions=i4x4,i8x8,p8x8,p4x4:weightp=1:deblock=0,0:"
          "keyint=90:scenecut=0:ipratio=1")
CASES = {
    "luma_fade": ((1, 1, 12), (1, 1, 0), (1, 1, 0)),
    "color_fade": ((1, 1, 12), (1, 1, 8), (1, 1, -10)),
    "color_gain": ((7, 8, 4), (7, 8, 16), (9, 8, -16)),
    "color_gain_pan": ((7, 8, 4), (7, 8, 16), (9, 8, -16)),
}


def encode(source, path, params=PARAMS, force_idr_at=None):
    force_idr = () if force_idr_at is None else (
        "-force_key_frames", f"expr:eq(n,{force_idr_at})", "-forced-idr", "1"
    )
    ffmpeg("-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", "640x360", "-r", "30",
           "-i", "pipe:0", "-c:v", "libx264", "-preset", "veryfast", "-profile:v",
           "high", "-qp", "18", "-x264-params", params, *force_idr, "-f", "h264", path,
           data=source)


def adjust(reference, weights):
    cb_end = LUMA + LUMA // 4
    planes = (reference[:LUMA], reference[LUMA:cb_end], reference[cb_end:])
    return b"".join(plane.translate(bytes(
        min(255, max(0, (sample * num + den // 2) // den + offset))
        for sample in range(256))) for plane, (num, den, offset) in zip(planes, weights))


def pan_with_patch(reference):
    panned = bytearray()
    offset = 0
    for scale in (1, 2, 2):
        width, height = WIDTH // scale, HEIGHT // scale
        shift = 2 // scale
        for y in range(height):
            row = reference[offset + y * width:offset + (y + 1) * width]
            panned.extend(row[shift:] + row[-1:] * shift)
        offset += width * height
    for y in range(240, 256):
        for x in range(400, 416):
            pos = y * WIDTH + x
            panned[pos] = min(255, panned[pos] + 3)
    return panned


def wrap(path, output):
    ffmpeg("-framerate", "30", "-f", "h264", "-i", path, "-c:v", "copy",
           "-bsf:v", "filter_units=remove_types=6|7|8|9", "-movflags",
           "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0", output)
    roundtrip = path.with_name("roundtrip.264")
    ffmpeg("-i", output, "-c:v", "copy", "-bsf:v", "h264_mp4toannexb", "-f", "h264", roundtrip)
    assert vcl(path) == vcl(roundtrip)


def export_pixels(path, dest, name):
    output = dest / (name + ".mp4")
    wrap(path, output)
    visible = decode(output)
    coded = ffmpeg("-threads", "1", "-apply_cropping", "0", "-i", output,
                   "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    assert len(visible) == 3 * FRAME_BYTES and len(coded) == 3 * CODED_BYTES
    (dest / (name + ".yuv")).write_bytes(visible)
    (dest / (name + "_coded.yuv")).write_bytes(coded)
    return visible, coded


def padding_pair(source, path, dest, expected_vcl):
    # At fixed QP18 the follow-on P ends in 0x2f at x264 index 2. The same
    # GOP encoded at indices 7..9 ends in 0x2e and remains valid under strict
    # CABAC tail checks. Extract full native NAL units of the second GOP.
    encode(source, path)
    fixed = vcl(path)
    assert fixed[:2] == expected_vcl[:2]
    original = dest / "color_gain_tail.mp4"
    wrap(path, original)
    index = 7
    encode(source[:FRAME_BYTES] * index + source, path, force_idr_at=index)
    units = [nal for nal in re.split(b"\x00\x00(?:\x00)?\x01", path.read_bytes())[1:] if nal]
    start = max(i for i, nal in enumerate(units) if nal[0] & 31 == 7)
    gop = units[start:]
    assert [nal[0] & 31 for nal in gop if nal[0] & 31 != 6] == [7, 8, 5, 1, 1]
    path.write_bytes(b"".join(b"\x00\x00\x00\x01" + nal for nal in gop))
    shifted = vcl(path)
    assert shifted[1] == fixed[1]
    assert shifted[2][:-1] == fixed[2][:-1] and len(fixed[2]) == 14
    assert (fixed[2][-1], shifted[2][-1]) == (0x2f, 0x2e)
    visible, coded = export_pixels(path, dest, "color_gain_shifted")
    assert decode(original) == visible
    return visible, coded


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    first = ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-frames:v", "1",
                   "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "native.264"
        encode(first, path)
        idr = decode(path)
        for name, weights in CASES.items():
            second = adjust(idr, weights)
            if name == "color_gain_pan":
                second = pan_with_patch(second)
            encode(first + second, path)
            prefix = vcl(path)
            p1 = decode(path)[FRAME_BYTES:]
            assert len(p1) == FRAME_BYTES
            source = first + second + p1
            encode(source, path, PARAMS + ":pbratio=8:zones=2,2,q=31")
            assert vcl(path)[:2] == prefix and [nal[0] & 31 for nal in vcl(path)] == [5, 1, 1]
            visible, coded = export_pixels(path, dest, name)
            assert visible == idr + p1 + p1
            assert coded[CODED_BYTES:2 * CODED_BYTES] == coded[2 * CODED_BYTES:]
            if name == "color_gain":
                assert padding_pair(source, path, dest, prefix) == (visible, coded)

        ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-frames:v", "3",
               "-pix_fmt", "yuv420p", "-c:v", "libx264", "-profile:v", "high", "-f", "mp4",
               "-movflags", "empty_moov+default_base_moof+frag_every_frame", dest / "default_x264.mp4")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
