"""Generate native x264 MP4 access units and offline FFmpeg pixel references."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "avc_cabac_ac"))
from generate import decode, ffmpeg


PARAMS = ("threads=1:ref=1:bframes=0:cabac=1:cabac-idc=0:8x8dct=1:"
          "partitions=i4x4,i8x8,p8x8,p4x4:weightp=0:deblock=0,0:"
          "keyint=90:scenecut=0:ipratio=1:aud=0")


REFERENCE_B_PARAMS = ("threads=1:ref=1:bframes=2:b-adapt=0:b-pyramid=normal:weightp=0:"
                      "weightb=0:keyint=90:scenecut=0:partitions=none:direct=spatial")


def annex_b_units(video):
    annex_b = ffmpeg("-i", video, "-c:v", "copy", "-bsf:v", "h264_mp4toannexb",
                     "-f", "h264", "pipe:1")
    units = [nal for nal in re.split(b"\x00\x00(?:\x00)?\x01", annex_b) if nal]
    slices = [i for i, nal in enumerate(units) if (nal[0] & 31) in (1, 5)]
    return units, slices


def escape_nal(raw):
    escaped = bytearray(raw[:1])
    zeros = 0
    for byte in raw[1:]:
        if zeros == 2 and byte <= 3:
            escaped.append(3)
            zeros = 0
        escaped.append(byte)
        zeros = zeros + 1 if byte == 0 else 0
    return bytes(escaped)


def write_shifted_l0_control(video):
    units, slices = annex_b_units(video)
    assert len(slices) == 8
    index = slices[3]
    nal = units[index]
    rbsp = bytes([nal[0]]) + nal[1:].replace(b"\x00\x00\x03", b"\x00\x00")
    bits = "".join(f"{byte:08b}" for byte in rbsp)
    # Exchange the last two distance codewords without changing their combined
    # length. Slot 1 now selects the IDR. Weights and CABAC payload are unchanged.
    assert bits[27:46] == "1110000100001100100"
    changed = bits[:30] + bits[40:41] + bits[39:40] + bits[30:39] + bits[41:]
    assert len(changed) == len(bits) and changed[46:] == bits[46:]
    escaped = escape_nal(int(changed, 2).to_bytes(len(changed) // 8, "big"))

    units[index] = escaped
    prefix = b"".join(b"\x00\x00\x00\x01" + unit for unit in units[:slices[4]])
    base = video.with_name(video.stem + "_l0_control")
    base.with_suffix(".nal").write_bytes(escaped)
    for suffix, size, options in ((".yuv", 345600, ()),
                                  ("_coded.yuv", 353280, ("-apply_cropping", "0"))):
        pixels = ffmpeg("-threads", "1", *options, "-f", "h264", "-i", "pipe:0",
                        "-pix_fmt", "yuv420p", "-fps_mode", "passthrough",
                        "-f", "rawvideo", "pipe:1", data=prefix)
        assert len(pixels) == 4 * size
        base.with_name(base.name + suffix).write_bytes(pixels[-size:])


def write_mmco1_controls(video, visible, coded):
    units, slices = annex_b_units(video)
    assert len(slices) == 4
    index = slices[2]
    nal = units[index]
    assert nal[:5].hex() == "419e4142bf"
    rbsp = nal.replace(b"\x00\x00\x03", b"\x00\x00")
    bits = "".join(f"{byte:08b}" for byte in rbsp[:5])
    assert bits[29] == "0" and bits[37:] == "111"

    variants = {
        "remove_idr": "1 010 010 1",       # MMCO 1, diff_minus1=1, end.
        "remove_p": "1 010 1 1",          # MMCO 1, diff_minus1=0, end.
        "unavailable": "1 010 011 1",     # MMCO 1, diff_minus1=2, end.
        "long_term": "1 011 1 1",        # MMCO 2, long_term_pic_num=0, end.
        "repeated": "1 010 010 010 010 1",  # Twice remove the same IDR.
    }
    marked = {}
    for name, commands in variants.items():
        header = bits[:29] + commands.replace(" ", "") + bits[30:37]
        header += "1" * (-len(header) % 8)
        # Keep the original (strict) CABAC payload intact.
        raw = int(header, 2).to_bytes(len(header) // 8, "big") + rbsp[5:]
        marked[name] = escape_nal(raw)
        (video.parent / ("mmco1_" + name + ".nal")).write_bytes(marked[name])

    # P frame_num 3, POC 8, one active L0 entry, one short-term reorder,
    # QP 31 and CABAC init 0. The all-skip payload is 00 00 00 00 01 0f
    # before escape insertion, shared by both authored P NALs.
    surviving = bytes.fromhex("419a64364435ff000003000003010f")
    removed = bytes.fromhex("419a64344435ff000003000003010f")
    (video.parent / "mmco1_follow_surviving.nal").write_bytes(surviving)
    (video.parent / "mmco1_follow_removed.nal").write_bytes(removed)

    unit_sets = (units[:index] + [marked["remove_idr"]] + units[index + 1:],
                 units[:index] + [marked["remove_p"], surviving])
    for authored, output_frames in zip(unit_sets, ((0, 1, 2, 3), (0, 1, 3, 0))):
        stream = b"".join(b"\x00\x00\x00\x01" + unit for unit in authored)
        for golden, size, options in ((visible, 345600, ()),
                                      (coded, 353280, ("-apply_cropping", "0"))):
            decoded = ffmpeg("-xerror", "-threads", "1", *options, "-f", "h264",
                             "-i", "pipe:0", "-pix_fmt", "yuv420p", "-fps_mode",
                             "passthrough", "-f", "rawvideo", "pipe:1", data=stream)
            expected = b"".join(golden[i * size:(i + 1) * size] for i in output_frames)
            assert decoded == expected


def packet_hashes(video):
    data = subprocess.check_output(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_packets",
         "-show_entries", "packet=data_hash", "-show_data_hash", "sha256", "-of", "json", video]
    )
    return [packet["data_hash"] for packet in json.loads(data)["packets"]]


def write_b_gop(dest, test_pattern, name, count, pyramid, *, start_frame=48, preroll=7, refs=2,
                bframes=2, qp=18):
    raw = ffmpeg("-f", "lavfi", "-i", test_pattern + f",trim=start_frame={start_frame},setpts=PTS-STARTPTS",
                 "-frames:v", str(count), "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    params = (f"threads=1:ref={refs}:bframes={bframes}:b-adapt=0:b-pyramid={pyramid}:weightp=0:"
              "weightb=1:keyint=90:scenecut=0:partitions=none:direct=spatial")
    return write_native_gop(dest, name, raw, count, params, preroll, qp=qp)


def write_native_gop(dest, name, raw, count, params, preroll, *, qp=18):
    video = dest / (name + ".mp4")
    with TemporaryDirectory() as tmp:
        source = Path(tmp) / "source.mp4"
        ffmpeg("-f", "rawvideo", "-s", "640x360", "-pix_fmt", "yuv420p", "-r", "30",
               "-i", "pipe:0", "-c:v", "libx264", "-profile:v", "high", "-preset", "veryfast",
               "-qp", str(qp), "-x264-params", params, "-force_key_frames", f"expr:eq(n,{preroll})",
               "-forced-idr", "1", source, data=raw[:345600] * preroll + raw)
        seek_us = (preroll * 1_000_000 + 29) // 30
        ffmpeg("-ss", f"{seek_us / 1_000_000:.6f}", "-i", source, "-c", "copy",
               "-movflags", "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0",
               video)
        packets = packet_hashes(video)
        assert len(packets) == count and packets == packet_hashes(source)[-count:]
    return video


def write_b_two_l0(dest, test_pattern):
    video = write_b_gop(dest, test_pattern, "b_two_l0", 4, "normal")
    units, slices = annex_b_units(video)
    assert len(slices) == 4
    last = slices[3]
    pps, = (unit for unit in units[:last] if (unit[0] & 31) == 8)
    # PPS weighted_bipred_idc at bits 18–19 is 2. Change only the final
    # non-reference B's PPS in the FFmpeg oracle, leaving its anchors intact.
    assert pps[2] & 0x30 == 0x20
    plain_pps = pps[:2] + bytes([pps[2] & ~0x20]) + pps[3:]
    plain = b"".join(b"\x00\x00\x00\x01" + unit
                     for unit in units[:last] + [plain_pps] + units[last:])

    # Same CABAC, but explicit L0 modifications select the nearest past
    # reference twice. FFmpeg decodes this diagnostic; the V subset rejects it.
    rbsp = units[last].replace(b"\x00\x00\x03", b"\x00\x00")
    bits = "".join(f"{byte:08b}" for byte in rbsp[:5])
    assert bits[27] == "0" and bits[38:] == "11"
    header = bits[:27] + "1" + "11" + "1000010000" + "00100" + bits[28:38]
    header += "1" * (-len(header) % 8)
    duplicate = escape_nal(int(header, 2).to_bytes(len(header) // 8, "big") + rbsp[5:])
    (dest / "b_two_l0_duplicate.nal").write_bytes(duplicate)
    duplicate_stream = b"".join(b"\x00\x00\x00\x01" + unit
                                for unit in units[:last] + [duplicate] + units[last + 1:])

    for suffix, size, opts in ((".yuv", 345600, ()),
                               ("_coded.yuv", 353280, ("-apply_cropping", "0"))):
        native = ffmpeg("-xerror", "-threads", "1", *opts, "-i", video, "-pix_fmt", "yuv420p",
                        "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1")
        assert len(native) == 4 * size
        (dest / ("b_two_l0" + suffix)).write_bytes(native)
        for name, stream in (("unweighted", plain), ("duplicate", duplicate_stream)):
            decoded = ffmpeg("-xerror", "-threads", "1", *opts, "-f", "h264", "-i", "pipe:0",
                             "-pix_fmt", "yuv420p", "-fps_mode", "passthrough",
                             "-f", "rawvideo", "pipe:1", data=stream)
            assert len(decoded) == len(native)
            assert decoded[:2 * size] == native[:2 * size] and decoded[3 * size:] == native[3 * size:]
            (dest / ("b_two_l0_" + name + suffix)).write_bytes(decoded[2 * size:3 * size])


def write_p_mmco1(dest, test_pattern, pyramid):
    name = "p_mmco1_" + pyramid
    video = write_b_gop(dest, test_pattern, name, 6, pyramid)
    alternate = None
    if pyramid == "strict":
        units, slices = annex_b_units(video)
        assert len(slices) == 6
        index = slices[4]
        raw = units[index].replace(b"\x00\x00\x03", b"\x00\x00")
        header = "".join(f"{byte:08b}" for byte in raw[:7])
        assert header[38:49] == "10101111111"
        variants = {
            "alternate": "1 010 011 1",      # Remove the IDR instead of the reference B.
            "unavailable": "1 010 00100 1",  # PicNum -1 is absent.
            "long_term": "1 011 1 1",        # MMCO 2 is outside the subset.
            "chained": "1 010 1 010 011 1",  # Remove two different short-term references.
            "empty": "1 1",                  # Adaptive flag, immediate terminator.
        }
        for variant, commands in variants.items():
            # Replace marking syntax only. Alignment precedes the original
            # bytes of CABAC data and its original tail.
            bits = header[:38] + commands.replace(" ", "") + header[44:49]
            bits += "1" * (-len(bits) % 8)
            prefix = int(bits, 2).to_bytes(len(bits) // 8, "big")
            nal = escape_nal(prefix + raw[7:])
            (dest / f"p_mmco1_{variant}.nal").write_bytes(nal)
            if variant == "alternate":
                alternate = b"".join(b"\x00\x00\x00\x01" + unit
                                     for unit in [*units[:index], nal, *units[index + 1:]])

    for suffix, size, opts in ((".yuv", 345600, ()),
                               ("_coded.yuv", 353280, ("-apply_cropping", "0"))):
        native = ffmpeg("-xerror", "-threads", "1", *opts, "-i", video, "-pix_fmt", "yuv420p",
                        "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1")
        assert len(native) == 6 * size
        (dest / (name + suffix)).write_bytes(native)
        if alternate is not None:
            changed = ffmpeg("-xerror", "-threads", "1", *opts, "-f", "h264", "-i", "pipe:0",
                             "-pix_fmt", "yuv420p", "-fps_mode", "passthrough", "-f",
                             "rawvideo", "pipe:1", data=alternate)
            # Only POC 8, displayed before the marking P, uses the changed list.
            assert len(changed) == len(native)
            assert changed[:4 * size] == native[:4 * size]
            assert changed[5 * size:] == native[5 * size:]
            assert sum(a != b for a, b in zip(changed[4 * size:5 * size],
                                              native[4 * size:5 * size])) == 2853
            (dest / ("p_mmco1_alternate" + suffix)).write_bytes(changed[4 * size:5 * size])


def write_p_mmco1_pair(dest, test_pattern):
    frame_bytes = 345600
    picks = (0, 22, 45, 68, 69, 70)
    source = ffmpeg("-f", "lavfi", "-i", test_pattern, "-frames:v", str(picks[-1] + 1),
                    "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    raw = b"".join(source[i * frame_bytes:(i + 1) * frame_bytes] for i in picks)
    params = ("threads=1:ref=2:bframes=2:b-adapt=1:b-bias=-30:b-pyramid=normal:weightp=0:"
              "weightb=1:keyint=90:scenecut=0:partitions=none:direct=spatial")
    video = write_native_gop(dest, "p_mmco1_pair", raw, len(picks), params, preroll=17)
    units, slices = annex_b_units(video)
    assert len(slices) == 6
    index = slices[4]
    rbsp = units[index].replace(b"\x00\x00\x03", b"\x00\x00")
    assert rbsp[:6] == bytes.fromhex("419a851444ff")
    header = "".join(f"{byte:08b}" for byte in rbsp[:6])
    # NAL bits 27–42: adaptive flag, MMCO 1 with differences-minus-one
    # 3 and 2, then termination. Bits 43–47 end the slice header.
    variants = {
        "alternate": "1 010 1 010 010 1",          # Remove both current L0 refs, PicNums 3 and 2.
        "duplicate": "1 010 00100 010 00100 1",    # Remove PicNum 0 twice.
        "missing": "1 010 00100 010 00101 1",      # PicNum -1 is absent.
        "third": "1 010 00100 010 011 010 010 1",   # Third live target is outside the subset.
        "other_op": "1 010 00100 011 1 1",         # Second command is MMCO 2.
    }
    for name, commands in variants.items():
        bits = header[:27] + commands.replace(" ", "") + header[43:]
        bits += "1" * (-len(bits) % 8)
        nal = escape_nal(int(bits, 2).to_bytes(len(bits) // 8, "big") + rbsp[6:])
        (dest / f"p_mmco1_pair_{name}.nal").write_bytes(nal)
        if name == "alternate":
            alternate = b"".join(b"\x00\x00\x00\x01" + unit
                                 for unit in [*units[:index], nal, *units[index + 1:]])

    for suffix, size, opts in ((".yuv", frame_bytes, ()),
                               ("_coded.yuv", 353280, ("-apply_cropping", "0"))):
        native = ffmpeg("-xerror", "-threads", "1", *opts, "-i", video, "-pix_fmt", "yuv420p",
                        "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1")
        changed = ffmpeg("-xerror", "-threads", "1", *opts, "-f", "h264", "-i", "pipe:0",
                         "-pix_fmt", "yuv420p", "-fps_mode", "passthrough", "-f",
                         "rawvideo", "pipe:1", data=alternate)
        # Only dependent B POC 8 (display index 4) uses a changed list.
        assert len(native) == len(changed) == 6 * size
        assert native[:4 * size] == changed[:4 * size] and native[5 * size:] == changed[5 * size:]
        assert sum(a != b for a, b in zip(native[4 * size:5 * size],
                                          changed[4 * size:5 * size])) == 43295
        (dest / ("p_mmco1_pair" + suffix)).write_bytes(native)
        (dest / ("p_mmco1_pair_alternate" + suffix)).write_bytes(changed[4 * size:5 * size])


def write_b_mmco1_pair(dest, test_pattern):
    video = write_b_gop(dest, test_pattern, "b_mmco1_pair", 7, "normal",
                        start_frame=40, preroll=16)
    units, slices = annex_b_units(video)
    assert len(slices) == 7
    index = slices[5]
    raw = units[index].replace(b"\x00\x00\x03", b"\x00\x00")
    header = "".join(f"{byte:08b}" for byte in raw[:7])
    # FFmpeg trace_headers at NAL bits 29–44: adaptive, two MMCO 1
    # operands (difference_minus1 = 3,1), then termination.
    assert header[29:45] == "1010001000100101" and header[52:] == "1111"
    variants = {
        "alternate": "1 010 011 010 010 1",       # Remove both active L0 refs, PicNums 1 and 2.
        "duplicate": "1 010 00100 010 00100 1",   # Target PicNum 0 twice.
        "missing": "1 010 00100 010 00101 1",     # Second PicNum -1 is absent.
        "third": "1 010 00100 010 010 010 011 1", # Third live target is outside the subset.
        "other_op": "1 010 00100 011 1 1",        # Second command is MMCO 2.
    }
    for name, commands in variants.items():
        bits = header[:29] + commands.replace(" ", "") + header[45:52]
        bits += "1" * (-len(bits) % 8)
        nal = escape_nal(int(bits, 2).to_bytes(len(bits) // 8, "big") + raw[7:])
        (dest / f"b_mmco1_pair_{name}.nal").write_bytes(nal)
        if name == "alternate":
            alternate = b"".join(b"\x00\x00\x00\x01" + unit
                                 for unit in [*units[:index], nal, *units[index + 1:]])

    for suffix, size, opts in ((".yuv", 345600, ()),
                               ("_coded.yuv", 353280, ("-apply_cropping", "0"))):
        native = ffmpeg("-xerror", "-threads", "1", *opts, "-i", video, "-pix_fmt", "yuv420p",
                        "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1")
        changed = ffmpeg("-xerror", "-threads", "1", *opts, "-f", "h264", "-i", "pipe:0",
                         "-pix_fmt", "yuv420p", "-fps_mode", "passthrough", "-f",
                         "rawvideo", "pipe:1", data=alternate)
        # Only dependent B POC 10 (display index 5) uses a changed list.
        assert len(native) == len(changed) == 7 * size
        assert native[:5 * size] == changed[:5 * size] and native[6 * size:] == changed[6 * size:]
        assert sum(a != b for a, b in zip(native[5 * size:6 * size],
                                          changed[5 * size:6 * size])) == 9412
        (dest / ("b_mmco1_pair" + suffix)).write_bytes(native)
        (dest / ("b_mmco1_pair_alternate" + suffix)).write_bytes(changed[5 * size:6 * size])


def write_b_three_l0(dest, test_pattern):
    name = "b_three_l0"
    video = write_b_gop(dest, test_pattern, name, 7, "normal",
                        start_frame=11, preroll=16, refs=3)
    units, slices = annex_b_units(video)
    assert len(slices) == 7
    index = slices[5]
    raw = units[index].replace(b"\x00\x00\x03", b"\x00\x00")
    header = "".join(f"{byte:08b}" for byte in raw[:7])
    assert raw[:7].hex() == "419e8445112d7f"
    variants = {
        # Explicit list [PicNum 1, 2, 1] replaces only slot 2 (was PicNum 0).
        "alternate": header[:27] + "1 1 011 010 1 1 1 00100".replace(" ", "") + header[28:52],
        "l1_two": header[:26] + "1 011 010".replace(" ", "") + header[27:52],
        "other_op": header[:29] + "1 011 1 1".replace(" ", "") + header[45:52],
    }
    for variant, bits in variants.items():
        bits += "1" * (-len(bits) % 8)
        nal = escape_nal(int(bits, 2).to_bytes(len(bits) // 8, "big") + raw[7:])
        (dest / f"{name}_{variant}.nal").write_bytes(nal)
        if variant == "alternate":
            alternate = b"".join(b"\x00\x00\x00\x01" + unit
                                 for unit in [*units[:index], nal, *units[index + 1:]])

    for suffix, size, opts in ((".yuv", 345600, ()),
                               ("_coded.yuv", 353280, ("-apply_cropping", "0"))):
        flags = ("-pix_fmt", "yuv420p", "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1")
        native = ffmpeg("-xerror", "-threads", "1", *opts, "-i", video, *flags)
        changed = ffmpeg("-xerror", "-threads", "1", *opts, "-f", "h264", "-i", "pipe:0",
                         *flags, data=alternate)
        assert len(native) == len(changed) == 7 * size
        assert native[:4 * size] == changed[:4 * size] and native[6 * size:] == changed[6 * size:]
        for display, expected in ((4, 4045), (5, 2713)):
            start, end = display * size, (display + 1) * size
            assert sum(a != b for a, b in zip(native[start:end], changed[start:end])) == expected
        (dest / (name + suffix)).write_bytes(native)


def write_b_earlier_l1(dest, test_pattern):
    name = "b_earlier_l1"
    video = write_b_gop(dest, test_pattern, name, 8, "normal",
                        start_frame=45, preroll=6, bframes=3, qp=22)
    units, slices = annex_b_units(video)
    assert len(slices) == 8
    index = slices[3]
    raw = units[index]
    # Start of CABAC is byte 6. Change only L1 list modification to select
    # PicNum 2 twice, keeping L1[0] and the original CABAC payload intact.
    assert raw[:6].hex() == "019e617449ff"
    replacement = bytes.fromhex("019e6174f08124ff") + raw[6:]
    (dest / (name + "_alternate.nal")).write_bytes(replacement)
    alternate = b"".join(b"\x00\x00\x00\x01" + unit
                         for unit in [*units[:index], replacement, *units[index + 1:]])

    for suffix, size, opts in ((".yuv", 345600, ()),
                               ("_coded.yuv", 353280, ("-apply_cropping", "0"))):
        flags = ("-pix_fmt", "yuv420p", "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1")
        native = ffmpeg("-xerror", "-threads", "1", *opts, "-i", video, *flags)
        changed = ffmpeg("-xerror", "-threads", "1", *opts, "-f", "h264", "-i", "pipe:0",
                         *flags, data=alternate)
        assert len(native) == len(changed) == 8 * size
        assert native[:size] == changed[:size] and native[2 * size:] == changed[2 * size:]
        assert sum(a != b for a, b in zip(native[size:2 * size], changed[size:2 * size])) == 6029
        (dest / (name + suffix)).write_bytes(native)


CORPUS_BOUNDED = ("threads=1:ref=2:bframes=2:b-adapt=0:b-pyramid=normal:"
                  "weightp=0:weightb=1:keyint=90:scenecut=0:partitions=none:direct=spatial")


def write_x264_corpus(dest):
    sources = (
        ("testsrc2", "testsrc2=s=640x360:r=30"),
        ("testsrc", "testsrc=s=640x360:r=30"),
        ("scroll", "smptehdbars=s=640x360:r=30,scroll=h=0.013:v=0.007"),
        ("automaton", "cellauto=s=640x360:r=30:random_seed=7"),
    )
    for source_name, source in sources:
        write_corpus_video(dest / f"corpus_{source_name}_default.mp4", source, ())
        write_corpus_video(dest / f"corpus_{source_name}_bounded.mp4", source,
                           ("-preset", "veryfast", "-qp", "18", "-x264-params", CORPUS_BOUNDED))
    write_corpus_video(dest / "testsrc2_default_25fps.mp4", "testsrc2=s=640x360:r=25", ())


def write_corpus_video(video, source, settings):
    # Encode directly into the test container, preserving all native packets.
    ffmpeg("-f", "lavfi", "-i", source, "-frames:v", "12", "-pix_fmt", "yuv420p",
           "-c:v", "libx264", "-profile:v", "high", *settings,
           "-movflags", "empty_moov+default_base_moof+frag_every_frame", video)
    for suffix, size, opts in ((".yuv", 345600, ()),
                               ("_coded.yuv", 353280, ("-apply_cropping", "0"))):
        pixels = ffmpeg("-xerror", "-threads", "1", *opts, "-i", video, "-pix_fmt",
                        "yuv420p", "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1")
        assert len(pixels) == 12 * size
        video.with_name(video.stem + suffix).write_bytes(pixels)


def write_dense_idr_control(video, expected_bytes, bins):
    units, slices = annex_b_units(video)
    index = slices[0]
    native = units[index]
    assert native[0] & 31 == 5 and len(native) == expected_bytes and native[-1] & 1
    # Independent FFmpeg instrumentation located a nonzero alignment bit
    # after the verified stop. Correct it only in a separately authored
    # normative control and add the minimum number of escaped zero words.
    minimum_bytes = (3 * (bins - 96 * 920) + 31) // 32
    words = (minimum_bytes - len(native) + 2) // 3
    assert words > 0
    padded = native[:-1] + bytes([native[-1] & 0xfe]) + b"\x00\x00\x03" * words
    start_code = b"\x00\x00\x00\x01"
    prefix = b"".join(start_code + unit for unit in units[:index]) + start_code
    for suffix, size, opts in ((".yuv", 345600, ()),
                               ("_coded.yuv", 353280, ("-apply_cropping", "0"))):
        def pixels(nal):
            return ffmpeg("-xerror", "-threads", "1", *opts, "-f", "h264", "-i", "pipe:0",
                          "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1", data=prefix + nal)
        reference = pixels(native)
        assert len(reference) == size and pixels(padded) == reference
        if video.stem == "dense_idr_over_limit":
            video.with_name(video.stem + suffix).write_bytes(reference)
    video.with_name(video.stem + "_zero_words.nal").write_bytes(padded)


def write_dense_p_control(dest):
    video = dest / "corpus_automaton_bounded.mp4"
    units, slices = annex_b_units(video)
    assert len(slices) == 12
    index = slices[1]
    native = units[index]
    # Independent arithmetic trace: 610,963 bins and a strict 10000000
    # stop/alignment byte. Preserve every original byte and append words.
    bins = 610963
    assert len(native) == 34122 and native[0] == 0x41 and native[-1] == 0x80
    minimum_bytes = (3 * (bins - 96 * 920) + 31) // 32
    words = (minimum_bytes - len(native) + 2) // 3
    assert words == 4959
    padded = native + b"\x00\x00\x03" * words
    units[index] = padded
    stream = b"".join(b"\x00\x00\x00\x01" + unit for unit in units)

    for suffix, size, opts in ((".yuv", 345600, ()),
                               ("_coded.yuv", 353280, ("-apply_cropping", "0"))):
        decoded = ffmpeg("-xerror", "-threads", "1", *opts, "-f", "h264", "-i", "pipe:0",
                         "-pix_fmt", "yuv420p", "-fps_mode", "passthrough", "-f",
                         "rawvideo", "pipe:1", data=stream)
        original = video.with_name(video.stem + suffix).read_bytes()
        # The modified P is a reference. This also checks all downstream pictures.
        assert len(decoded) == 12 * size and decoded == original
    (dest / "dense_p_zero_words.nal").write_bytes(padded)


def write_dense_idr_limit_cases(dest):
    for name, length, bins in (("default", 143227, 1830321), ("bounded", 247987, 4353878)):
        write_dense_idr_control(dest / f"corpus_automaton_{name}.mp4", length, bins)
    # This additional native IDR exceeds even the opt-in work limit.
    over_limit = dest / "dense_idr_over_limit.mp4"
    ffmpeg("-f", "lavfi", "-i", "cellauto=s=640x360:r=30:random_seed=7", "-frames:v", "1",
           "-pix_fmt", "yuv420p", "-c:v", "libx264", "-profile:v", "high", "-preset",
           "veryfast", "-qp", "14", "-x264-params", CORPUS_BOUNDED,
           "-movflags", "empty_moov+default_base_moof+frag_every_frame", over_limit)
    write_dense_idr_control(over_limit, 283601, 5002861)


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    test_pattern = "testsrc2=s=640x360:r=30"
    for name, count, source, settings in (
        ("native_sei", 2, test_pattern, ("-preset", "veryfast", "-qp", "18", "-x264-params",
                                        PARAMS, "-use_editlist", "0")),
        ("default_x264", 3, test_pattern, ()),
        ("default_x264_four", 4, test_pattern, ()),
        ("default_x264_shifted", 8, test_pattern + ",trim=start_frame=6,setpts=PTS-STARTPTS", ()),
        ("reference_b", 4, test_pattern + ",trim=start_frame=48,setpts=PTS-STARTPTS",
         ("-preset", "veryfast", "-qp", "18", "-x264-params", REFERENCE_B_PARAMS)),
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
        if name == "default_x264_shifted":
            write_shifted_l0_control(video)
        if name == "reference_b":
            write_mmco1_controls(video, visible, coded)
    write_b_two_l0(dest, test_pattern)
    for pyramid in ("normal", "strict"):
        write_p_mmco1(dest, test_pattern, pyramid)
    write_b_mmco1_pair(dest, test_pattern)
    write_b_three_l0(dest, test_pattern)
    write_b_earlier_l1(dest, test_pattern)
    write_p_mmco1_pair(dest, test_pattern)
    write_x264_corpus(dest)
    write_dense_idr_limit_cases(dest)
    write_dense_p_control(dest)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
