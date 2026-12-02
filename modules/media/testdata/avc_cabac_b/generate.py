"""Generate the 640x360 native x264 I/P/B/P fixture and FFmpeg reference planes."""

import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import ffmpeg


FRAME_SIZE = 345600
CODED_SIZE = 353280
PARAMS = ("threads=1:ref=1:bframes=1:b-adapt=0:b-pyramid=none:direct=none:"
          "weightp=0:weightb=0:cabac=1:cabac-idc=0:8x8dct=1:partitions=none:"
          "deblock=0,0:keyint=90:scenecut=0:ipratio=1:pbratio=1")


def encode(frames, output, *options, params=PARAMS):
    ffmpeg("-f", "rawvideo", "-s", "640x360", "-pix_fmt", "yuv420p", "-r", "30",
           "-i", "pipe:0", "-c:v", "libx264", "-preset", "veryfast",
           "-profile:v", "high", "-qp", "18", "-x264-params", params,
           *options, output, data=frames)


def decode(video, *options):
    return ffmpeg("-threads", "1", *options, "-i", video,
                  "-fps_mode", "passthrough", "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")


def pictures(scratch):
    source = ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-frames:v", "1",
                    "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    seed = scratch / "seed.264"
    encode(source, seed, "-f", "h264")
    earlier = decode(seed)
    shifted = bytearray()
    offset = 0
    shapes = ((640, 360, 2), (320, 180, 1), (320, 180, 1))
    for width, height, shift in shapes:
        for y in range(height):
            row = earlier[offset + y * width:offset + (y + 1) * width]
            shifted.extend(row[shift:] + row[-1:] * shift)
        offset += width * height
    ip = scratch / "ip.264"
    encode(source + shifted, ip, "-f", "h264")
    later = decode(ip)[-FRAME_SIZE:]
    middle = bytearray()
    offset = 0
    for width, height, shift in shapes:
        edge = 8 * shift
        for y in range(height):
            for x in range(width):
                anchor = earlier if (x // edge + y // edge) % 2 else later
                middle.append(anchor[offset + y * width + x])
        offset += width * height
    return source + middle + shifted


def packet_hashes(video):
    index = subprocess.check_output(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_packets",
         "-show_entries", "packet=data_hash", "-show_data_hash", "sha256", "-of", "json", video],
    )
    return [packet["data_hash"] for packet in json.loads(index)["packets"]]


def encode_final(frames, source, suffix=""):
    # Select the complete GOP starting at the forced second IDR. That GOP
    # has strict CABAC tails on the pinned x264 version without bit edits.
    encode(frames[:FRAME_SIZE] * 7 + frames, source, "-force_key_frames", "expr:eq(n,7)",
           "-forced-idr", "1", "-movflags", "+faststart", params=PARAMS + suffix)


def select_gop(source, output, count):
    ffmpeg("-ss", "0.233334", "-i", source, "-map", "0:v:0", "-c:v", "copy",
           "-movflags", "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0",
           output)
    original = packet_hashes(source)[-count:]
    assert packet_hashes(output) == original
    return original


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="nico-avc-b-") as tmp:
        scratch = Path(tmp)
        frames = pictures(scratch)
        first_source, first_gop = scratch / "base-source.mp4", scratch / "base.mp4"
        encode_final(frames, first_source)
        first_packets = select_gop(first_source, first_gop, 3)
        later = decode(first_gop)[-FRAME_SIZE:]

        source, output = scratch / "four-source.mp4", dest / "explicit-b.mp4"
        # The appended P repeats the later anchor. This zone selection
        # produces a strict native CABAC tail for that P on x264 r3108.
        encode_final(frames + later, source, ":pbratio=8:zones=8,8,q=0/10,10,q=31")
        assert select_gop(source, output, 4)[:3] == first_packets
        visible = decode(output)
        coded = decode(output, "-apply_cropping", "0")
        unfiltered = decode(output, "-skip_loop_filter", "noref")
        assert len(visible) == len(unfiltered) == 4 * FRAME_SIZE
        assert len(coded) == 4 * CODED_SIZE
        (dest / "explicit-b.yuv").write_bytes(visible)
        (dest / "explicit-b-coded.yuv").write_bytes(coded)
        (dest / "explicit-b-unfiltered.yuv").write_bytes(unfiltered)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
