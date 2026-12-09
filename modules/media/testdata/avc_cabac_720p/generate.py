"""Generate native 720p30 x264 fixtures and independent FFmpeg references."""

import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


def ffmpeg(*args, data=None):
    return subprocess.check_output(["ffmpeg", "-nostdin", "-v", "error", "-y", *args], input=data)


def ffprobe(video, *args):
    result = subprocess.check_output(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", *args, "-of", "json", video]
    )
    return json.loads(result)


def write_reference(video, count):
    display = ffprobe(video, "-show_frames", "-show_streams", "-show_entries",
                      "stream=width,height,time_base,level:frame=best_effort_timestamp,pict_type")
    stream, = display["streams"]
    assert (stream["width"], stream["height"]) == (1280, 720) and stream["level"] >= 31
    numerator, timescale = map(int, stream["time_base"].split("/"))
    assert numerator == 1 and timescale % 30 == 0
    timestamps = [frame["best_effort_timestamp"] for frame in display["frames"]]
    assert len(timestamps) == count
    assert set(frame["pict_type"] for frame in display["frames"]) == {"I", "P", "B"}
    assert all(b - a == timescale // 30 for a, b in zip(timestamps, timestamps[1:]))
    packets = ffprobe(video, "-show_packets", "-show_entries", "packet=dts,pts")["packets"]
    assert len(packets) == count
    assert sorted(packet["pts"] for packet in packets) == timestamps
    assert all(a["dts"] < b["dts"] for a, b in zip(packets, packets[1:]))
    assert any(a["pts"] > b["pts"] for a, b in zip(packets, packets[1:]))
    video.with_suffix(".pts").write_text(
        str(timescale) + "\n" + "\n".join(str(pts) for pts in timestamps) + "\n"
    )
    video.with_suffix(".packets").write_text(
        "".join(f"{packet['dts']} {packet['pts']}\n" for packet in packets)
    )
    flags = ("-pix_fmt", "yuv420p", "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1")
    visible = ffmpeg("-xerror", "-threads", "1", "-i", video, *flags)
    coded = ffmpeg("-xerror", "-threads", "1", "-apply_cropping", "0", "-i", video, *flags)
    size = 1280 * 720 * 3 // 2
    assert len(visible) == size * count and visible == coded
    assert len({visible[i:i + size] for i in range(0, len(visible), size)}) == count
    video.with_suffix(".yuv").write_bytes(visible)


MUX = ("-movflags", "empty_moov+default_base_moof+frag_every_frame")


def encode(video, source, count, *extra):
    ffmpeg("-f", "lavfi", "-i", source, "-frames:v", str(count), "-pix_fmt", "yuv420p",
           "-c:v", "libx264", "-threads", "1", "-preset", "medium", "-crf", "23",
           "-profile:v", "high", *extra, *MUX, video)


def write_strict(dest):
    video = dest / "strict.mp4"
    count, frame_bytes = 6, 1280 * 720 * 3 // 2
    raw = ffmpeg("-f", "lavfi", "-i", "testsrc2=s=1280x720:r=30", "-frames:v", str(count),
                 "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    assert len(raw) == count * frame_bytes
    params = ("threads=1:ref=2:bframes=3:b-adapt=0:b-pyramid=normal:weightp=0:"
              "weightb=1:keyint=90:scenecut=0:partitions=none:direct=spatial")
    with TemporaryDirectory() as tmp:
        source = Path(tmp) / "encoded.mp4"
        ffmpeg("-f", "rawvideo", "-s", "1280x720", "-pix_fmt", "yuv420p", "-r", "30",
               "-i", "pipe:0", "-c:v", "libx264", "-profile:v", "high", "-preset", "veryfast",
               "-qp", "22", "-x264-params", params, "-force_key_frames", "expr:eq(n,30)",
               "-forced-idr", "1", source, data=raw[:frame_bytes] * 30 + raw)
        ffmpeg("-ss", "1.0000333333333333", "-i", source, "-c:v", "copy", *MUX,
               "-use_editlist", "0", video)
        packet_args = ("-show_packets", "-show_entries", "packet=data_hash",
                       "-show_data_hash", "sha256")
        original = ffprobe(source, *packet_args)["packets"]
        remuxed = ffprobe(video, *packet_args)["packets"]
        assert len(remuxed) == count and remuxed == original[-count:]
    write_reference(video, count)


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    for name, source in (
        ("medium", "testsrc2=s=1280x720:r=30"),
        ("low", "smptehdbars=s=1280x720:r=30,scroll=h=0.004:v=0.002"),
    ):
        video = dest / (name + ".mp4")
        encode(video, source, 24)
        write_reference(video, 24)

    write_strict(dest)

    encode(dest / "narrow.mp4", "color=s=1264x720:r=30", 1)
    encode(dest / "tall.mp4", "color=s=1280x736:r=30", 1)
    encode(dest / "cropped.mp4", "color=s=1278x720:r=30", 1)
    encode(dest / "five_refs.mp4", "color=s=1280x720:r=30", 1, "-x264-params", "ref=5")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
