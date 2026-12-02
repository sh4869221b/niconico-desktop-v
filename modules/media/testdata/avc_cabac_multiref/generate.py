"""Generate unchanged x264 two-reference 360p fixtures with offline FFmpeg oracles."""

import argparse
from pathlib import Path
import re
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import decode, ffmpeg, vcl


WIDTH, HEIGHT = 640, 360
LUMA = WIDTH * HEIGHT
SIZE = LUMA * 3 // 2
CODED_SIZE = WIDTH * 368 * 3 // 2
PLANES = ((640, 360), (320, 180), (320, 180))
PARAMS = ("threads=1:ref=2:bframes=0:cabac=1:cabac-idc=0:8x8dct=1:"
          "partitions=i4x4,i8x8,p8x8,p4x4:weightp={weight}:deblock=0,0:"
          "keyint=90:scenecut=0:ipratio=1")


def encode(frames, path, weight=0, prefix=0, qp=None, mixed_refs=False):
    params = PARAMS.format(weight=weight)
    if mixed_refs:
        params += ":mixed-refs=1"
    if qp is not None:
        p3 = prefix + 3
        params += f":pbratio=8:zones={p3},{p3},q={qp}"
        if len(frames) > 4:
            params += f"/{p3 + 1},{prefix + 19},q=31"
    idr = () if prefix == 0 else (
        "-force_key_frames", f"expr:eq(n,{prefix})", "-forced-idr", "1"
    )
    ffmpeg("-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", "640x360", "-r", "30",
           "-i", "pipe:0", "-c:v", "libx264", "-preset", "veryfast", "-profile:v",
           "high", "-qp", "18", "-x264-params", params, *idr, "-f", "h264", path,
           data=frames[0] * prefix + b"".join(frames))
    if prefix:
        units = [unit for unit in re.split(b"\x00\x00(?:\x00)?\x01", path.read_bytes())[1:]
                 if unit]
        start = max(index for index, unit in enumerate(units) if unit[0] & 31 == 7)
        # Copy the complete second GOP, with all emitted NAL bytes unchanged.
        path.write_bytes(b"".join(b"\x00\x00\x00\x01" + unit for unit in units[start:]))
    assert [unit[0] & 31 for unit in vcl(path)] == [5] + [1] * (len(frames) - 1)


def source_pictures(first, path, weight, checker=False):
    encode([first], path, weight, mixed_refs=checker)
    idr = decode(path)
    previous = bytearray()
    offset = 0
    for width, height in PLANES:
        shift = 8 if width == WIDTH else 4
        for y in range(height):
            row = idr[offset + y * width:offset + (y + 1) * width]
            previous.extend(row[shift:] + row[-1:] * shift)
        offset += width * height
    encode([first, previous], path, weight, mixed_refs=checker)
    p1 = decode(path)[SIZE:]
    mixed = bytearray()
    offset = 0
    for width, height in PLANES:
        for y in range(height):
            row = offset + y * width
            if checker:
                edge = 8 if width == WIDTH else 4
                for x in range(0, width, edge):
                    reference = idr if (x // edge + y // edge) % 2 == 0 else p1
                    mixed.extend(reference[row + x:row + x + edge])
            else:
                mixed.extend(idr[row:row + width // 2])
                mixed.extend(p1[row + width // 2:row + width])
        offset += width * height
    if weight:
        for i, value in enumerate(mixed):
            offset = 12 if i < LUMA else (6 if i < LUMA + LUMA // 4 else 4)
            mixed[i] = min(255, value + offset)
    return [first, previous, mixed], p1


def export(path, dest, name, count):
    video = dest / (name + ".mp4")
    ffmpeg("-framerate", "30", "-f", "h264", "-i", path, "-c:v", "copy",
           "-bsf:v", "filter_units=remove_types=6|7|8|9", "-movflags",
           "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0", video)
    roundtrip = path.with_name("roundtrip.264")
    ffmpeg("-i", video, "-c:v", "copy", "-bsf:v", "h264_mp4toannexb", "-f", "h264", roundtrip)
    assert vcl(roundtrip) == vcl(path)
    visible = decode(video)
    coded = ffmpeg("-threads", "1", "-apply_cropping", "0", "-i", video,
                   "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    assert visible == decode(path) and len(visible) == count * SIZE and len(coded) == count * CODED_SIZE
    (dest / (name + ".yuv")).write_bytes(visible)
    (dest / (name + "_coded.yuv")).write_bytes(coded)
    return visible


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    first = ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-frames:v", "1",
                   "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "native.264"
        frames, p1 = source_pictures(first, path, 0)
        frames.append(p1)
        encode(frames, path, prefix=7, qp=22)
        first_four = vcl(path)
        last = decode(path)[-SIZE:]
        # P3 is identical even when x264's flush marker changes between indices 10 and 11.
        encode(frames, path, prefix=8, qp=22)
        assert vcl(path)[3] == first_four[3]
        encode(frames + [last] * 14, path, prefix=7, qp=22)
        assert vcl(path)[:4] == first_four
        visible = export(path, dest, "wrap", 18)
        assert visible[3 * SIZE:] == last * 15

        frames, _ = source_pictures(first, path, 1)
        encode(frames, path, weight=1)
        last = decode(path)[-SIZE:]
        encode(frames + [last], path, weight=1, prefix=7, qp=31)
        visible = export(path, dest, "weighted", 4)
        assert visible[2 * SIZE:] == last * 2

        frames, _ = source_pictures(first, path, 0, checker=True)
        encode(frames, path, prefix=7, qp=22, mixed_refs=True)
        export(path, dest, "checker", 3)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
