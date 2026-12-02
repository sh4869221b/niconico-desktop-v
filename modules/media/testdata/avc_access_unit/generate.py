"""Generate native x264 MP4 access units and offline FFmpeg pixel references."""

import argparse
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import decode, ffmpeg


PARAMS = ("threads=1:ref=1:bframes=0:cabac=1:cabac-idc=0:8x8dct=1:"
          "partitions=i4x4,i8x8,p8x8,p4x4:weightp=0:deblock=0,0:"
          "keyint=90:scenecut=0:ipratio=1:aud=0")


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    test_pattern = "testsrc2=s=640x360:r=30"
    for name, count, source, settings in (
        ("native_sei", 2, test_pattern, ("-preset", "veryfast", "-qp", "18", "-x264-params",
                                        PARAMS, "-use_editlist", "0")),
        ("default_x264", 3, test_pattern, ()),
        ("default_x264_four", 4, test_pattern, ()),
        ("default_x264_shifted", 8, test_pattern + ",trim=start_frame=6,setpts=PTS-STARTPTS", ()),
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


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
