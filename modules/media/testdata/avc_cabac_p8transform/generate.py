"""Generate native x264 High CABAC inter transform and reference fixtures."""

import argparse
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import PARAMS, decode, ffmpeg, vcl


PAN = (PARAMS.replace("partitions=none", "partitions=i4x4,i8x8,p8x8,p4x4")
       .replace("no-deblock=1", "deblock=0,0"))
MIXED = ("ref=1:bframes=0:cabac=1:8x8dct=1:weightp=0:deblock=0,0:keyint=100:"
         "scenecut=0:partitions=p8x8:subme=7:me=umh:threads=1:aud=1:ipratio=1")
SMALL = (64, 32, 5, 19, "medium", MIXED)


def encode(data, path, width, height, fps, qp, preset, settings):
    ffmpeg("-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", f"{width}x{height}", "-r", str(fps),
           "-i", "pipe:0", "-c:v", "libx264", "-preset", preset, "-profile:v", "high",
           "-qp", str(qp), "-x264-params", settings, "-f", "h264", path, data=data)


def save(dest, path, name, fps, oracle):
    video = dest / (name + ".mp4")
    ffmpeg("-framerate", str(fps), "-f", "h264", "-i", path, "-c:v", "copy",
           "-bsf:v", "filter_units=remove_types=6|7|8|9", "-movflags",
           "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0", video)
    with tempfile.TemporaryDirectory() as tmp:
        roundtrip = Path(tmp) / "roundtrip.264"
        ffmpeg("-i", video, "-c:v", "copy", "-bsf:v", "h264_mp4toannexb", "-f", "h264", roundtrip)
        assert vcl(roundtrip) == vcl(path)
    assert decode(video) == oracle
    (dest / (name + ".yuv")).write_bytes(oracle)
    return video


def pan_source(first):
    output = bytearray()
    offset = 0
    for width, height, dx in ((640, 360, 2), (320, 180, 1), (320, 180, 1)):
        for y in range(height):
            row = first[offset + y * width:offset + (y + 1) * width]
            output += row[dx:] + row[-1:] * dx
        offset += width * height
    for y in range(240, 256):
        for x in range(400, 416):
            output[y * 640 + x] += 3
    return output


def pan_sequence(dest, path):
    first = ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-frames:v", "1",
                   "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    size = len(first)
    options = (640, 360, 30, 18, "veryfast")
    encode(first, path, *options, PAN)
    idr, idr_units = decode(path), vcl(path)
    second = pan_source(idr)
    encode(first + second, path, *options, PAN)
    pair, pair_units = decode(path), vcl(path)
    assert pair[:size] == idr and pair_units[:1] == idr_units
    assert len(pair) == 2 * size and pair[size:] != idr
    # Feed the reconstructed P back to x264. Frame 2's QP is 31 so the
    # native all-skip CABAC tail ends at the byte boundary.
    encode(first + second + pair[size:], path, *options, PAN + ":pbratio=8:zones=2,2,q=31")
    units, oracle = vcl(path), decode(path)
    assert [nal[0] & 31 for nal in units] == [5, 1, 1] and units[:2] == pair_units
    assert oracle == pair + pair[size:]
    video = save(dest, path, "pan_p8_360p", 30, oracle)
    store_p_filter_control(dest, video, "pan_p8_360p", size, oracle)
    coded = ffmpeg("-threads", "1", "-apply_cropping", "0", "-i", video,
                   "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    assert len(coded) == 3 * 640 * 368 * 3 // 2
    (dest / "pan_p8_360p_coded.yuv").write_bytes(coded)


def store_p_filter_control(dest, video, name, size, oracle):
    unfiltered = decode(video, "nokey")
    assert unfiltered[:size] == oracle[:size] and unfiltered[size:] != oracle[size:]
    (dest / (name + "_unfiltered_p.yuv")).write_bytes(unfiltered)


def small_source():
    return bytes(70 + ((x * 9 + y * 11 + x * y % 47 + plane * 53) % 200) // 4
                 for plane, scale in enumerate((1, 2, 2))
                 for y in range(32 // scale) for x in range(64 // scale))


def mixed_sequence(dest, path):
    width, height = 64, 32
    size = width * height * 3 // 2
    first = small_source()
    encode(first, path, *SMALL)
    idr, idr_units = decode(path), vcl(path)
    second = bytearray(idr)
    ramp = (-3, -2, -1, 0, 0, 1, 2, 3)
    for y in range(height):
        for x in range(width):
            mb = x // 16 + 4 * (y // 16)
            if mb in (2, 5):
                delta = 5 if x % 16 < 4 and y % 16 < 4 and (x + y) % 2 == 0 else 0
            else:
                delta = (ramp[x % 8] + ramp[y % 8]) // 2
            second[y * width + x] += delta
    encode(first + second, path, *SMALL)
    pair, pair_units = decode(path), vcl(path)
    assert pair[:size] == idr and pair_units[:1] == idr_units
    third = bytearray(pair[size:])
    for y in range(4):
        for x in range(y % 2, 4, 2):
            third[y * width + x] += 10
    encode(first + second + third, path, *SMALL)
    triple, triple_units = decode(path), vcl(path)
    assert triple[:2 * size] == pair and triple_units[:2] == pair_units
    encode(first + second + third + triple[2 * size:], path, *SMALL)
    units, oracle = vcl(path), decode(path)
    assert [nal[0] & 31 for nal in units] == [5, 1, 1, 1] and units[:3] == triple_units
    assert oracle == triple + triple[2 * size:]
    video = save(dest, path, "mixed_p8_64x32", 5, oracle)
    store_p_filter_control(dest, video, "mixed_p8_64x32", size, oracle)


def square_subpartitions(dest, path):
    first = small_source()
    encode(first, path, *SMALL)
    idr, units = decode(path), vcl(path)
    second = bytearray()
    offset = 0
    shifts = ((0, 0), (2, 0), (0, 2), (-2, -2))
    for plane, scale in enumerate((1, 2, 2)):
        width, height = 64 // scale, 32 // scale
        for y in range(height):
            for x in range(width):
                lx, ly = x * scale, y * scale
                region = lx % 16 // 8 + 2 * (ly % 16 // 8)
                dx, dy = shifts[region] if lx // 16 in (1, 2) else (0, 0)
                sx = min(width - 1, max(0, x + dx // scale))
                sy = min(height - 1, max(0, y + dy // scale))
                bump = ((x + y) % 8 - 4) // 4 if plane == 0 and lx // 16 == 1 else 0
                second.append(idr[offset + sy * width + sx] + bump)
        offset += width * height
    encode(first + second, path, *SMALL)
    oracle = decode(path)
    assert oracle[:len(idr)] == idr and oracle[len(idr):] != idr
    assert vcl(path)[:1] == units and [nal[0] & 31 for nal in vcl(path)] == [5, 1]
    save(dest, path, "squares_p8_64x32", 5, oracle)


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "native.264"
        pan_sequence(dest, path)
        mixed_sequence(dest, path)
        square_subpartitions(dest, path)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
