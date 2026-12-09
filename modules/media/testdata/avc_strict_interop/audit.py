"""Check first-IDR transport boundaries and generate authored tail controls."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess


def run(*args, data=None):
    return subprocess.check_output(args, input=data)


def packet_bytes(video):
    fields = run("ffprobe", "-v", "error", "-select_streams", "v:0", "-show_streams",
                 "-show_packets", "-show_entries", "stream=nal_length_size:packet=pos,size",
                 "-of", "json", video)
    parsed = json.loads(fields)
    stream, = parsed["streams"]
    assert int(stream["nal_length_size"]) == 4
    file = video.read_bytes()
    for packet in parsed["packets"]:
        start = int(packet["pos"])
        end = start + int(packet["size"])
        assert 0 <= start < end <= len(file)
        yield file[start:end]


def indexed_nals(packet):
    index = 0
    while index < len(packet):
        assert index + 4 <= len(packet)
        size = int.from_bytes(packet[index:index + 4], "big")
        index += 4
        end = index + size
        assert size >= 2 and end <= len(packet)
        yield index, packet[index:end]
        index = end


def vcl_from_avcc(packet):
    result, = ((offset, nal) for offset, nal in indexed_nals(packet) if nal[0] & 31 in (1, 5))
    return result


def annex_nals(stream):
    return [unit for unit in re.split(b"\x00\x00(?:\x00)?\x01", stream) if unit]


def annex_stream(units):
    return b"".join(b"\x00\x00\x00\x01" + unit for unit in units)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def check(dest, name, video, cabac_start, consumed, cursor_ffmpeg):
    avcc = list(packet_bytes(video))
    offset, first = vcl_from_avcc(avcc[0])
    assert first[0] & 31 == 5
    annex_b = run("ffmpeg", "-v", "error", "-i", video, "-c:v", "copy",
                  "-bsf:v", "h264_mp4toannexb", "-f", "h264", "pipe:1")
    units = annex_nals(annex_b)
    slices = [index for index, unit in enumerate(units) if unit[0] & 31 in (1, 5)]
    assert [units[index] for index in slices] == [vcl_from_avcc(packet)[1] for packet in avcc]
    if cursor_ffmpeg is not None:
        # Reference executable reports the scalar logical counter after terminate=1
        # and the CABAC start byte relative to FFmpeg's NAL-header-inclusive buffer.
        path = dest / (name + ".264")
        path.write_bytes(annex_b)
        result = subprocess.run(
            [cursor_ffmpeg, "-v", "error", "-xerror", "-threads", "1", "-i", path,
             "-f", "null", "-"], capture_output=True, check=True
        )
        trace = re.search(rb"AUDIT (\d+) header (\d+)", result.stderr)
        assert trace is not None and tuple(map(int, trace.groups())) == (consumed, cabac_start + 1)

    rbsp = first[1:].replace(b"\x00\x00\x03", b"\x00\x00")
    stop = 8 * cabac_start + consumed - 1
    width = 8 * len(rbsp) - stop - 1
    assert 2 <= width <= 7 and 0 <= stop < len(rbsp) * 8
    alignment = first[-1] & ((1 << width) - 1)
    assert first[-1] & (1 << width) and alignment == 1

    (dest / (name + ".txt")).write_text(
        f"{digest(avcc[0])}\n{digest(first)}\n{offset}\n{len(first)}\n{len(rbsp)}\n{stop}\n{width}\n"
    )
    # Develop an alignment-only control in a copy. The native packet remains intact.
    repaired = first[:-1] + bytes([first[-1] & 0xFE])
    units[slices[0]] = repaired
    corrected = annex_stream(units)
    for suffix, opts in ((".yuv", ()), ("_coded.yuv", ("-apply_cropping", "0"))):
        golden = video.with_name(video.stem + suffix)
        if not golden.exists():
            # The 720p generator has independently established coded == visible.
            golden = video.with_suffix(".yuv")
        decoded = run("ffmpeg", "-v", "error", "-xerror", "-threads", "1", *opts,
                      "-f", "h264", "-i", "pipe:0", "-pix_fmt", "yuv420p", "-fps_mode",
                      "passthrough", "-f", "rawvideo", "pipe:1", data=corrected)
        assert decoded == golden.read_bytes()
    print(name, "AVCC", len(avcc[0]), digest(avcc[0]), "VCL offset", offset, len(first),
          digest(first), "RBSP", len(rbsp), "CABAC start", cabac_start, "consumed", consumed,
          "stop", stop, "width", width, "last byte", f"{first[-1]:02x}")


def write_native_filler(dest):
    # Raw encapsulation is deliberate. x264 accounts for the in-band parameter
    # sets in its VBV model, so direct MP4 output can produce different VCL.
    native = run("ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i",
                 "color=green:s=640x360:r=30", "-frames:v", "9", "-c:v", "libx264",
                 "-b:v", "500k", "-maxrate", "500k", "-bufsize", "25k", "-x264-params",
                 "filler=1:nal-hrd=none:bframes=0:ref=1:weightp=0:threads=1:aud=1",
                 "-f", "h264", "pipe:1")
    raw_path = dest / "native_filler.264"
    raw_path.write_bytes(native)
    video = dest / "strict_filler.mp4"
    run("ffmpeg", "-nostdin", "-v", "error", "-y", "-r", "30", "-i", raw_path, "-c:v", "copy",
        "-bsf:v", "extract_extradata=remove=1", "-use_editlist", "0", "-movflags",
        "empty_moov+default_base_moof+frag_every_frame", video)
    packets = list(packet_bytes(video))
    nals = [nal for packet in packets for _, nal in indexed_nals(packet)]
    native_nals = annex_nals(native)
    assert len(packets) == 9 and nals == [nal for nal in native_nals if nal[0] & 31 not in (7, 8)]
    assert [len(list(indexed_nals(packet))[-1][1]) for packet in packets[:2]] == [931, 2055]
    without_filler = annex_stream(nal for nal in native_nals if nal[0] & 31 != 12)

    for suffix, size, opts in ((".yuv", 345600, ()),
                               ("_coded.yuv", 353280, ("-apply_cropping", "0"))):
        flags = ("-pix_fmt", "yuv420p", "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1")
        args = ("ffmpeg", "-v", "error", "-xerror", "-threads", "1", *opts)
        pixels = run(*args, "-i", video, *flags)
        assert len(pixels) == size * len(packets)
        assert pixels == run(*args, "-f", "h264", "-i", "pipe:0", *flags, data=without_filler)
        video.with_name(video.stem + suffix).write_bytes(pixels)
    print("native Annex B filler", digest(native), "remuxed MP4", digest(video.read_bytes()))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("avc360", type=Path)
    parser.add_argument("avc720", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--cursor-ffmpeg", type=Path)
    args = parser.parse_args()
    args.destination.mkdir(parents=True, exist_ok=True)
    # CABAC start excludes the NAL header. Counts were measured by independent
    # scalar FFmpeg arithmetic, including the 9 initial bits.
    cases = (
        ("360_scroll", args.avc360 / "corpus_scroll_default.mp4", 5, 8637),
        ("720_low", args.avc720 / "low.mp4", 5, 12146),
        ("720_medium", args.avc720 / "medium.mp4", 4, 182220),
    )
    for name, video, start, consumed in cases:
        check(args.destination, name, video, start, consumed, args.cursor_ffmpeg)
    write_native_filler(args.destination)


if __name__ == "__main__":
    main()
