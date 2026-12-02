"""Generate a native x264 four-reference 360p stream and FFmpeg oracles."""

import argparse
from pathlib import Path
import re
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import decode, ffmpeg, vcl


VISIBLE = 640 * 360 * 3 // 2
CODED = 640 * 368 * 3 // 2
PLANES = ((640, 360, 1), (320, 180, 2), (320, 180, 2))
PARAMS = ("threads=1:ref={refs}:bframes=0:cabac=1:cabac-idc=0:8x8dct=1:"
          "partitions=i4x4,i8x8,p8x8,p4x4:mixed-refs=1:weightp=0:deblock=0,0:"
          "keyint=90:scenecut=0:ipratio=1:pbratio=8")


def encode(frames, path, refs=4, prefix=0, zones=""):
    force_idr = () if prefix == 0 else (
        "-force_key_frames", f"expr:eq(n,{prefix})", "-forced-idr", "1"
    )
    ffmpeg("-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", "640x360", "-r", "30",
           "-i", "pipe:0", "-c:v", "libx264", "-preset", "veryfast", "-profile:v",
           "high", "-qp", "18", "-x264-params", PARAMS.format(refs=refs) + zones,
           *force_idr, "-f", "h264", path, data=frames[0] * prefix + b"".join(frames))
    if prefix:
        units = [unit for unit in re.split(b"\x00\x00(?:\x00)?\x01", path.read_bytes())[1:] if unit]
        start = max(i for i, unit in enumerate(units) if unit[0] & 31 == 7)
        # Keep the second GOP and its SPS/PPS. The NAL units are unchanged.
        path.write_bytes(b"".join(b"\x00\x00\x00\x01" + unit for unit in units[start:]))
    assert [unit[0] & 31 for unit in vcl(path)] == [5] + [1] * (len(frames) - 1)


def source_pictures(first, path):
    pictures = [first]
    references = []
    for lift in (0, 12, 23, 26):
        if lift:
            lifted = bytes(min(255, value + lift) for value in references[0])
            pictures.append(lifted)
        encode(pictures, path)
        references.append(decode(path)[-VISIBLE:])

    # For P4, use each earlier reconstruction in one quarter of the MBs.
    mosaic = bytearray()
    offset = 0
    for width, height, scale in PLANES:
        for y in range(height):
            for x in range(width):
                mb_col, mb_row = x * scale // 16, y * scale // 16
                reference = references[(mb_col + 2 * mb_row) % 4]
                mosaic.append(reference[offset + y * width + x])
        offset += width * height
    return pictures + [mosaic]


def mux(path, video):
    ffmpeg("-framerate", "30", "-f", "h264", "-i", path, "-c:v", "copy",
           "-bsf:v", "filter_units=remove_types=6|7|8|9", "-movflags",
           "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0", video)
    roundtrip = path.with_name("roundtrip.264")
    ffmpeg("-i", video, "-c:v", "copy", "-bsf:v", "h264_mp4toannexb", "-f", "h264", roundtrip)
    assert vcl(roundtrip) == vcl(path)


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    first = ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-frames:v", "1",
                   "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "native.264"
        frames = source_pictures(first, path)
        encode(frames, path, prefix=7)
        first_five = vcl(path)
        initial = decode(path)
        # By P5, the original IDR has left the DPB. Use the old P1 as input.
        frames.append(initial[VISIBLE:2 * VISIBLE])
        zones = ":zones=12,12,q=18/13,24,q=31"
        encode(frames, path, prefix=7, zones=zones)
        first_six = vcl(path)
        assert first_six[:5] == first_five
        p5 = decode(path)[-VISIBLE:]
        # Repeat the reconstructed P5 at QP31 to cross the frame_num wrap.
        encode(frames + [p5] * 12, path, prefix=7, zones=zones)
        assert vcl(path)[:6] == first_six
        video = dest / "fourref_wrap.mp4"
        mux(path, video)
        visible = decode(video)
        coded = ffmpeg("-threads", "1", "-apply_cropping", "0", "-i", video,
                       "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
        assert visible == decode(path) == initial + p5 * 13
        assert len(visible) == 18 * VISIBLE and len(coded) == 18 * CODED
        (dest / "fourref_wrap.yuv").write_bytes(visible)
        (dest / "fourref_wrap_coded.yuv").write_bytes(coded)

        encode([first], path, refs=5)
        mux(path, dest / "five_slots.mp4")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
