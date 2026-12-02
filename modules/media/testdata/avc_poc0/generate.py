"""Generate bounded POC 0 fixtures and independently verify them with FFmpeg."""

import argparse
import hashlib
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import decode, ffmpeg


START_CODE = b"\x00\x00\x00\x01"
BASELINE_ORDERS = [(2, -2), (6, 1), (14, -1), (22, 0)]
BASELINE_ORDERS += [(top, (top // 4) % 3 - 1) for top in range(26, 79, 4)]
BASELINE_ORDERS += [(2, -2), (6, 1)]  # A fresh IDR and reference P.
PAN_CABAC_SHA256 = (
    "0534b411dc47087edc18fa5950053bc536997d365ce34a3a2bcdeebb679d7e86",
    "4419e8017bf9455028c058426c2710d291c6e2f2945652638e43d1ae50aa3405",
    "dfeb6f01175d6bb7303a25a07b0e362e99eb6f1d0e5efe4eb9cf082e827dcf0f",
)


def bits(data):
    return "".join(f"{sample:08b}" for sample in data)


def pack(bit_string):
    assert len(bit_string) % 8 == 0
    return bytes(int(bit_string[i:i + 8], 2) for i in range(0, len(bit_string), 8))


def align(bit_string, bit):
    return bit_string + bit * (-len(bit_string) % 8)


def ue(value):
    word = f"{value + 1:b}"
    return "0" * (len(word) - 1) + word


def se(value):
    return ue(2 * abs(value) - int(value > 0))


def ebsp(rbsp):
    out = bytearray()
    zeros = 0
    for byte in rbsp:
        if zeros == 2 and byte <= 3:
            out.append(3)
            zeros = 0
        out.append(byte)
        zeros = zeros + 1 if byte == 0 else 0
    return bytes(out)


def nal(header, bit_string):
    return bytes([header]) + ebsp(pack(align(bit_string + "1", "0")))


def vcl_and_parameters(blob):
    return [unit for unit in re.split(b"\x00\x00(?:\x00)?\x01", blob)
            if unit and (unit[0] & 31) in (1, 5, 7, 8)]


def mp4_nals(video):
    return vcl_and_parameters(ffmpeg("-i", video, "-c", "copy", "-bsf:v",
                                    "h264_mp4toannexb", "-f", "h264", "pipe:1"))


def mux(units, path, video):
    path.write_bytes(b"".join(START_CODE + unit for unit in units))
    ffmpeg("-framerate", "30", "-f", "h264", "-i", path, "-c:v", "copy",
           "-bsf:v", "filter_units=remove_types=6|7|8|9", "-movflags",
           "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0", video)
    # h264_mp4toannexb repeats the stored SPS/PPS before a second IDR.
    actual = mp4_nals(video)
    assert actual[:2] == units[:2]
    assert [unit for unit in actual if unit[0] & 31 in (1, 5)] == units[2:]


def ffmpeg_orders(video):
    result = subprocess.run(
        ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "debug", "-threads", "1",
         "-debug", "pict", "-err_detect", "explode", "-nofind_stream_info",
         "-i", video, "-f", "null", "-"],
        stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, check=True)
    # FFmpeg 7.1.5 initializes prev_poc_msb to 1 << 16 on IDR, even for POC 0.
    return [(int(top) - 65536, int(bottom) - 65536) for top, bottom in
            re.findall(rb"slice:1 .*?poc:(-?\d+)/(-?\d+) ref:", result.stderr)]


def baseline_idr(order, pixels, index):
    top, delta = order
    header = ue(0) + ue(2) + ue(0) + "0000" + ue(index) + f"{top % 16:04b}" + se(delta)
    header += "00" + se(0) + ue(1)  # short-term IDR, QP 26, filter disabled
    return nal(0x65, align(header + ue(25), "0") + bits(pixels))


def baseline_p(frame, order, motion=4, flags="000", header_byte=0x41):
    top, delta = order
    header = ue(0) + ue(0) + ue(0) + f"{frame % 16:04b}{top % 16:04b}" + se(delta)
    header += flags + se(0) + ue(1)  # simple list and marking, QP 26, filter disabled
    return nal(header_byte, header + ue(0) + ue(0) + se(motion) + se(0) + ue(0))


def baseline(dest, path):
    # Sequence with four-bit frame_num and POC LSB, one reference, one 16x16 MB.
    sps_header = bits(bytes([66, 0, 10]))  # Baseline, level 1.0
    sps_header += ue(0) * 4 + ue(1) + "0"  # SPS id, frame bits, POC type, POC bits, refs, gaps
    sps_header += ue(0) * 2 + "1100"  # MB width/height, frame-only, direct8, crop, VUI
    sps = nal(0x67, sps_header)
    # CAVLC, bottom delta present, one slice group and list 0 ref, filter syntax.
    pps = nal(0x68, "1101111000111100")
    units = [sps, pps]
    pictures = []
    for i, order in enumerate(BASELINE_ORDERS):
        if i in (0, len(BASELINE_ORDERS) - 2):
            reset = i
            pixels = bytes(32 + (i * 7 + x * 13 + y * 5) % 192
                           for y in range(16) for x in range(16)) + bytes([101]) * 64 + bytes([151]) * 64
            units.append(baseline_idr(order, pixels, int(i != 0)))
        else:
            motion = 4 if i % 2 else -4
            units.append(baseline_p(i - reset, order, motion))
            pixels = bytes(pixels[y * 16 + max(0, min(15, x + motion // 4))]
                           for y in range(16) for x in range(16)) + pixels[256:]
        pictures.append(pixels)
    video = dest / "baseline_wrap.mp4"
    mux(units, path, video)
    assert ffmpeg_orders(video) == [(top, top + delta) for top, delta in BASELINE_ORDERS]
    visible = decode(video)
    assert visible == b"".join(pictures)
    (dest / "baseline_wrap.yuv").write_bytes(visible)

    # Replace the second P independently to exercise rollback after nonzero POC.
    for name, unit in {
        "reorder": baseline_p(2, (5, 0)),
        "duplicate": baseline_p(2, (6, 0)),
        "field_overlap": baseline_p(2, (8, -1)),
        "modify_list": baseline_p(2, (14, -1), flags="01" + ue(0) + ue(0) + ue(3) + "0"),
        "mmco5": baseline_p(2, (14, -1), flags="001" + ue(5) + ue(0)),
        "nonref": baseline_p(1, (14, -1), flags="00", header_byte=0x01),
        "bad_idr": baseline_idr((2, -1), pictures[0], 1),
    }.items():
        (dest / (name + ".avcc-sample")).write_bytes(len(unit).to_bytes(4, "big") + unit)


def rbsp(unit):
    return unit[1:].replace(b"\x00\x00\x03", b"\x00\x00")


def coded(video):
    return ffmpeg("-threads", "1", "-apply_cropping", "0", "-i", video,
                  "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")


def high(source, dest, path, with_delta):
    units = mp4_nals(source)
    assert [unit[0] & 31 for unit in units] == [7, 8, 5, 1, 1]
    # Positions exclude the NAL header and are pinned to color_gain_pan.
    sps = bits(rbsp(units[0])).rstrip("0")
    assert sps[33:39] == "011010"  # ue(2) POC type, ue(1) max refs
    out = [units[0][:1] + ebsp(pack(align(sps[:33] + "11" + sps[36:], "0"))), units[1]]
    if with_delta:
        pps = bits(rbsp(units[1]))
        assert pps[3] == "0"
        out[1] = units[1][:1] + ebsp(pack(pps[:3] + "1" + pps[4:]))
    orders = []
    lsbs = (0, 2, 5) if with_delta else (0, 2, 4)
    for unit, pos, end, lsb, delta, digest in zip(
            units[2:], (14, 11, 11), (20, 83, 31), lsbs, (0, 1, -1), PAN_CABAC_SHA256):
        raw = rbsp(unit)
        old = bits(raw)
        aligned = (end + 7) // 8 * 8
        assert old[end:aligned] == "1" * (aligned - end)
        pocs = f"{lsb:04b}" + (se(delta) if with_delta else "")
        head = pack(align(old[:pos] + pocs + old[pos:end], "1"))
        payload = raw[aligned // 8:]
        assert hashlib.sha256(payload).hexdigest() == digest
        authored = unit[:1] + ebsp(head + payload)
        assert rbsp(authored)[len(head):] == payload
        out.append(authored)
        orders.append((lsb, lsb + (delta if with_delta else 0)))
    name = "high_delta" if with_delta else "high"
    video = dest / (name + ".mp4")
    mux(out, path, video)
    assert ffmpeg_orders(video) == orders
    visible, full = decode(video), coded(video)
    assert visible == decode(source) and full == coded(source)
    assert len(visible) == 3 * 345600 and len(full) == 3 * 353280
    (dest / (name + ".yuv")).write_bytes(visible)
    (dest / (name + "_coded.yuv")).write_bytes(full)


def native_negative(dest, path):
    ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-frames:v", "2",
           "-c:v", "libx264", "-profile:v", "high", "-preset", "veryfast", "-qp", "18",
           "-x264-params", "ref=1:bframes=1:b-pyramid=none:b-adapt=1:scenecut=0:threads=1:weightp=0",
           "-f", "h264", path)
    units = vcl_and_parameters(path.read_bytes())
    assert [unit[0] & 31 for unit in units] == [7, 8, 5, 1]
    video = dest / "native_two_slots.mp4"
    # Use mux directly on the intact native NAL units, including its SPS/PPS.
    mux(units, path, video)
    assert ffmpeg_orders(video) == [(0, 0), (2, 2)]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("weighted_pan", type=Path, help="generated color_gain_pan.mp4")
    args = parser.parse_args()
    args.directory.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as temp:
        scratch = Path(temp) / "samples.264"
        baseline(args.directory, scratch)
        high(args.weighted_pan, args.directory, scratch, False)
        high(args.weighted_pan, args.directory, scratch, True)
        native_negative(args.directory, scratch)
