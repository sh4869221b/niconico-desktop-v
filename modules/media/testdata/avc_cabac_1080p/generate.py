"""Generate native Level-4.0 1080p30 inputs and display/coded FFmpeg references."""

import argparse
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_720p"))
from generate import MUX, encode, ffmpeg, ffprobe


def write_reference(video, count):
    display = ffprobe(video, "-show_frames", "-show_streams", "-show_entries",
                      "stream=width,height,time_base,level:frame=best_effort_timestamp,pict_type")
    stream, = display["streams"]
    assert (stream["width"], stream["height"], stream["level"]) == (1920, 1080, 40)
    numerator, timescale = map(int, stream["time_base"].split("/"))
    assert numerator == 1 and timescale % 30 == 0
    pts = [frame["best_effort_timestamp"] for frame in display["frames"]]
    assert len(pts) == count and {frame["pict_type"] for frame in display["frames"]} == {"I", "P", "B"}
    assert all(b - a == timescale // 30 for a, b in zip(pts, pts[1:]))
    packets = ffprobe(video, "-show_packets", "-show_entries", "packet=dts,pts")["packets"]
    assert len(packets) == count and sorted(packet["pts"] for packet in packets) == pts
    assert all(a["dts"] < b["dts"] for a, b in zip(packets, packets[1:]))
    assert any(a["pts"] > b["pts"] for a, b in zip(packets, packets[1:]))
    video.with_suffix(".pts").write_text(
        str(timescale) + "\n" + "\n".join(str(p) for p in pts) + "\n"
    )
    video.with_suffix(".packets").write_text(
        "".join(f"{packet['dts']} {packet['pts']}\n" for packet in packets)
    )

    flags = ("-pix_fmt", "yuv420p", "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1")
    visible = ffmpeg("-xerror", "-threads", "1", "-i", video, *flags)
    coded = ffmpeg("-xerror", "-threads", "1", "-apply_cropping", "0", "-i", video, *flags)
    full_y = 1920 * 1088
    out_y = 1920 * 1080
    assert len(visible) == count * 3110400 and len(coded) == count * 3133440
    hidden_differs = False
    for i in range(count):
        full = coded[i * 3133440:(i + 1) * 3133440]
        show = visible[i * 3110400:(i + 1) * 3110400]
        assert show == full[:out_y] + full[full_y:full_y + out_y // 4] + full[5 * full_y // 4:5 * full_y // 4 + out_y // 4]
        for start, width, height in ((0, 1920, 1080), (full_y, 960, 540), (5 * full_y // 4, 960, 540)):
            edge = start + width * height
            hidden = full[edge:edge + width * (8 if start == 0 else 4)]
            hidden_differs |= hidden != full[edge - width:edge] * (len(hidden) // width)
    if video.stem == "low":
        assert hidden_differs, "the coded oracle needs distinct pixels in the hidden rows"
    video.with_suffix(".yuv").write_bytes(visible)
    video.with_name(video.stem + "_coded.yuv").write_bytes(coded)


def write_strict(dest):
    video = dest / "strict.mp4"
    raw = ffmpeg("-f", "lavfi", "-i",
                 "testsrc2=s=1920x1080:r=30,trim=start_frame=23:end_frame=29,setpts=PTS-STARTPTS",
                 "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    assert len(raw) == 6 * 3110400
    params = ("threads=1:ref=2:bframes=3:b-adapt=0:b-pyramid=normal:weightp=0:"
              "weightb=1:keyint=90:scenecut=0:partitions=none:direct=spatial")
    with TemporaryDirectory() as tmp:
        source = Path(tmp) / "encoded.mp4"
        ffmpeg("-f", "rawvideo", "-s", "1920x1080", "-pix_fmt", "yuv420p", "-r", "30",
               "-i", "pipe:0", "-an", "-c:v", "libx264", "-profile:v", "high", "-preset",
               "veryfast", "-qp", "22", "-x264-params", params, "-force_key_frames",
               "expr:eq(n,9)", "-forced-idr", "1", source, data=raw[:3110400] * 9 + raw)
        ffmpeg("-ss", "0.3000333333333333", "-i", source, "-c", "copy", *MUX,
               "-use_editlist", "0", video)
        packet_args = ("-show_packets", "-show_entries", "packet=data_hash", "-show_data_hash", "sha256")
        original = ffprobe(source, *packet_args)["packets"]
        remuxed = ffprobe(video, *packet_args)["packets"]
        assert len(remuxed) == 6 and remuxed == original[-6:]
    write_reference(video, 6)


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    for name, source in (
        ("low", "smptehdbars=s=1920x1080:r=30,scroll=h=0.003:v=0.001"),
        ("medium", "testsrc2=s=1920x1080:r=30"),
    ):
        video = dest / (name + ".mp4")
        encode(video, source, 20)
        write_reference(video, 20)
    write_strict(dest)
    encode(dest / "uncropped.mp4", "color=s=1920x1088:r=30", 1)
    encode(dest / "narrow.mp4", "color=s=1904x1080:r=30", 1)
    encode(dest / "five_refs.mp4", "color=s=1920x1080:r=30", 1, "-x264-params", "ref=5")
    encode(dest / "multi_slice.mp4", "color=s=1920x1080:r=30", 1, "-x264-params", "slices=2")
    # Same display height as the probe, with a different coded origin.
    ffmpeg("-i", dest / "uncropped.mp4", "-c:v", "copy", "-bsf:v",
           "h264_metadata=crop_top=8:crop_bottom=0", *MUX, dest / "top_crop.mp4")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
