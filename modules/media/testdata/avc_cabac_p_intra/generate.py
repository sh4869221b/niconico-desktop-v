"""Generate ordinary testsrc2 High CABAC P-intra fixtures with native x264 NALs."""

import argparse
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import PARAMS, decode, ffmpeg, vcl


WIDTH, HEIGHT = 640, 360
FRAME_BYTES = WIDTH * HEIGHT * 3 // 2
SETTINGS = (PARAMS.replace("partitions=none", "partitions=i4x4,i8x8,p8x8,p4x4")
            .replace("no-deblock=1", "deblock=0,0"))
# Encoder-side QPs of source frames 2 through 11. The first two stay at QP 18.
MOVING_QPS = (31, 18, 30, 32, 18, 36, 18, 18, 20, 18)


def zone_settings(qps):
    zones = "/".join(f"{index},{index},q={qp}" for index, qp in enumerate(qps, 2))
    return SETTINGS + ":pbratio=8:zones=" + zones


def encode(source, path, settings):
    ffmpeg("-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", "640x360", "-r", "30",
           "-i", "pipe:0", "-c:v", "libx264", "-preset", "veryfast", "-profile:v",
           "high", "-qp", "18", "-x264-params", settings, "-f", "h264", path, data=source)


def wrap(path, video):
    ffmpeg("-framerate", "30", "-f", "h264", "-i", path, "-c:v", "copy",
           "-bsf:v", "filter_units=remove_types=6|7|8|9", "-movflags",
           "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0", video)
    with tempfile.TemporaryDirectory() as tmp:
        roundtrip = Path(tmp) / "roundtrip.264"
        ffmpeg("-i", video, "-c:v", "copy", "-bsf:v", "h264_mp4toannexb", "-f", "h264", roundtrip)
        assert vcl(roundtrip) == vcl(path)


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    count = 2 + len(MOVING_QPS)
    source = ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-frames:v", str(count),
                    "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    assert len(source) == count * FRAME_BYTES
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "native.264"
        # Fixed-QP sequence exhibits the strict padding rejection on frame 2.
        encode(source[:3 * FRAME_BYTES], path, SETTINGS)
        fixed = vcl(path)
        wrap(path, dest / "fixed_qp18.mp4")

        # A native constrained PPS is a separate unsupported P-intra option.
        encode(source[:2 * FRAME_BYTES], path, SETTINGS + ":constrained-intra=1")
        wrap(path, dest / "constrained_p_intra.mp4")

        encode(source, path, zone_settings(MOVING_QPS))
        moving_nals = vcl(path)
        moving_yuv = decode(path)
        assert moving_nals[:2] == fixed[:2]
        assert len(moving_yuv) == len(source)

        # Append the filtered reconstruction from the final moving picture.
        # QP 31 produces a native all-skip slice with a complete CABAC tail.
        last = moving_yuv[-FRAME_BYTES:]
        encode(source + last, path, zone_settings(MOVING_QPS + (31,)))
        units = vcl(path)
        assert units[:-1] == moving_nals
        assert [unit[0] & 31 for unit in units] == [5] + [1] * count
        video = dest / "ordinary_p_intra_360p.mp4"
        wrap(path, video)
        visible = decode(video)
        assert visible == decode(path) == moving_yuv + last
        (dest / "ordinary_p_intra_360p.yuv").write_bytes(visible)
        coded = ffmpeg("-threads", "1", "-apply_cropping", "0", "-i", video, "-pix_fmt",
                       "yuv420p", "-f", "rawvideo", "pipe:1")
        assert len(coded) == (count + 1) * WIDTH * 368 * 3 // 2
        (dest / "ordinary_p_intra_360p_coded.yuv").write_bytes(coded)
        unfiltered = decode(video, "nokey")
        assert unfiltered[:FRAME_BYTES] == visible[:FRAME_BYTES] and unfiltered != visible
        (dest / "ordinary_p_intra_360p_unfiltered_p.yuv").write_bytes(unfiltered)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
