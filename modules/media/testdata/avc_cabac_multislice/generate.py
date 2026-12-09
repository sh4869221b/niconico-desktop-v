"""Generate native 360p AVC slice fixtures and independent FFmpeg oracles."""

import argparse
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_720p"))
from generate import MUX, ffmpeg, ffprobe


def encode(video, slices, count, *, force="", filtered=False, zones=""):
    params = (
        f"threads=1:sliced-threads=0:slices={slices}:keyint=30:scenecut=0:"
        f"ref=1:bframes={2 if filtered else 0}:b-adapt=0:weightp=0"
    )
    if not filtered:
        params += ":no-deblock=1"
    if zones:
        params += f":zones={zones}"
    force_args = ("-force_key_frames", force, "-forced-idr", "1") if force else ()
    ffmpeg(
        "-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-frames:v", str(count), "-an",
        "-c:v", "libx264", "-profile:v", "high", "-preset", "veryfast",
        "-qp", "22", "-pix_fmt", "yuv420p", "-x264-params", params,
        *force_args, *MUX, "-use_editlist", "0", video,
    )


def slices_in_packet(packet):
    starts = []
    pos = 0
    while pos < len(packet):
        length = int.from_bytes(packet[pos:pos + 4], "big")
        pos += 4
        assert 2 <= length <= len(packet) - pos
        if packet[pos] & 31 in (1, 5):
            # These addresses fit before an emulation-prevention byte is possible.
            bits = "".join(f"{byte:08b}" for byte in packet[pos + 1:pos + 4])
            zeros = len(bits) - len(bits.lstrip("0"))
            assert 2 * zeros + 1 <= len(bits)
            starts.append(int(bits[:2 * zeros + 1], 2) - 1)
        pos += length
    return starts


def write_reference(video, starts_by_packet, types):
    display = ffprobe(video, "-show_frames", "-show_streams", "-show_entries",
                      "stream=width,height,time_base,profile:frame=best_effort_timestamp,pict_type")
    stream, = display["streams"]
    assert (stream["width"], stream["height"], stream["profile"]) == (640, 360, "High")
    numerator, timescale = map(int, stream["time_base"].split("/"))
    assert numerator == 1 and timescale % 30 == 0
    pictures = display["frames"]
    pts = [frame["best_effort_timestamp"] for frame in pictures]
    assert len(pts) == len(starts_by_packet) and {frame["pict_type"] for frame in pictures} == types
    assert all(b - a == timescale // 30 for a, b in zip(pts, pts[1:]))
    packets = ffprobe(video, "-show_packets", "-show_entries", "packet=dts,pts,pos,size")["packets"]
    assert len(packets) == len(pts) and sorted(packet["pts"] for packet in packets) == pts
    assert all(a["dts"] < b["dts"] for a, b in zip(packets, packets[1:]))
    data = video.read_bytes()
    for packet, starts in zip(packets, starts_by_packet):
        pos, size = int(packet["pos"]), int(packet["size"])
        assert slices_in_packet(data[pos:pos + size]) == starts
    video.with_suffix(".packets").write_text(
        "".join(f"{p['dts']} {p['pts']}\n" for p in packets)
    )
    video.with_suffix(".pts").write_text(str(timescale) + "\n" + "\n".join(map(str, pts)) + "\n")

    output = ("-pix_fmt", "yuv420p", "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1")
    visible = ffmpeg("-xerror", "-threads", "1", "-i", video, *output)
    coded = ffmpeg("-xerror", "-threads", "1", "-apply_cropping", "0", "-i", video, *output)
    ny, cy = 640 * 360, 640 * 368
    visible_size, coded_size = ny * 3 // 2, cy * 3 // 2
    assert len(visible) == len(pts) * visible_size and len(coded) == len(pts) * coded_size
    assert len({visible[i:i + visible_size] for i in range(0, len(visible), visible_size)}) == len(pts)
    for index in range(len(pts)):
        full = coded[index * coded_size:(index + 1) * coded_size]
        assert visible[index * visible_size:(index + 1) * visible_size] == (
            full[:ny] + full[cy:cy + ny // 4] + full[5 * cy // 4:5 * cy // 4 + ny // 4]
        )
    video.with_suffix(".yuv").write_bytes(visible)
    video.with_name(video.stem + "_coded.yuv").write_bytes(coded)


def write_filter_witness(video, threads):
    # Make a flat, small luma step at x=0 across the shared boundary
    # without removing the moving pattern elsewhere in the source.
    source = (
        "testsrc2=s=640x360:r=30,"
        "geq=lum='if(lt(X,64)*between(Y,176,207),100+4*gte(Y,192),lum(X,Y))'"
        ":cb='cb(X,Y)':cr='cr(X,Y)'"
    )
    params = (
        f"threads={threads}:sliced-threads={int(threads == 2)}:slices=2:keyint=30:scenecut=0:"
        "ref=1:bframes=0:b-adapt=0:weightp=0"
    )
    ffmpeg(
        "-f", "lavfi", "-i", source, "-frames:v", "8", "-an", "-c:v", "libx264",
        "-profile:v", "high", "-preset", "veryfast", "-qp", "31", "-pix_fmt", "yuv420p",
        "-x264-params", params, "-force_key_frames", "expr:gte(t,0)", "-forced-idr", "1",
        *MUX, "-use_editlist", "0", video,
    )
    write_reference(video, [[0, 480]] * 8, {"I"})
    return ffmpeg(
        "-xerror", "-threads", "1", "-skip_loop_filter", "all", "-apply_cropping", "0",
        "-i", video, "-pix_fmt", "yuv420p", "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1",
    )


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    for name, slices, idr_only, filtered, types in [
        ("single_idr", 1, True, False, {"I"}),
        ("two_idr", 2, True, False, {"I"}),
        ("single_ip", 1, False, False, {"I", "P"}),
        ("two_ipb", 2, False, True, {"I", "P", "B"}),
    ]:
        video = dest / (name + ".mp4")
        encode(video, slices, 8, force="expr:gte(t,0)" if idr_only else "", filtered=filtered)
        write_reference(video, [[0] if slices == 1 else [0, 480]] * 8, types)

    video = dest / "reference_chain.mp4"
    # x264 changes the slice count only for the second input picture.
    encode(video, 1, 4, force="expr:lt(n,2)", zones="1,1,slices=2")
    write_reference(video, [[0], [0, 480], [0], [0]], {"I", "P"})

    # Two sliced threads emit idc=2; the single-thread control emits idc=0.
    band = dest / "two_idr_filter_band.mp4"
    unfiltered = write_filter_witness(band, 2)
    assert unfiltered == write_filter_witness(dest / "two_idr_filter_cross.mp4", 1)
    band.with_name(band.stem + "_unfiltered_coded.yuv").write_bytes(unfiltered)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
