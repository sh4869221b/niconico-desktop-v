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
PLANES = ((0, 640, 360, 1), (230400, 320, 180, 2), (288000, 320, 180, 2))
PARAMS = ("threads=1:ref=1:bframes=1:b-adapt=0:b-pyramid=none:direct=none:"
          "weightp=0:weightb=0:cabac=1:cabac-idc=0:8x8dct=1:partitions=none:"
          "deblock=0,0:keyint=90:scenecut=0:ipratio=1:pbratio=1")


def encode(frames, output, *options, params=PARAMS, rate=("-qp", "18")):
    ffmpeg("-f", "rawvideo", "-s", "640x360", "-pix_fmt", "yuv420p", "-r", "30",
           "-i", "pipe:0", "-c:v", "libx264", "-preset", "veryfast",
           "-profile:v", "high", *rate, "-x264-params", params,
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
    shifted = pan(earlier, 2)
    ip = scratch / "ip.264"
    encode(source + shifted, ip, "-f", "h264")
    later = decode(ip)[-FRAME_SIZE:]
    return source + checkerboard(earlier, later) + shifted


def pan(picture, shift_luma):
    shifted = bytearray()
    for offset, width, height, subsampling in PLANES:
        shift = shift_luma // subsampling
        for y in range(height):
            row = picture[offset + y * width:offset + (y + 1) * width]
            shifted.extend(row[shift:] + row[-1:] * shift)
    return shifted


def checkerboard(earlier, later):
    middle = bytearray(FRAME_SIZE)
    for offset, width, height, subsampling in PLANES:
        edge = 16 // subsampling
        for y in range(height):
            for x in range(0, width, edge):
                anchor = earlier if (x // edge + y // edge) % 2 else later
                index = offset + y * width + x
                middle[index:index + edge] = anchor[index:index + edge]
    return middle

def packet_hashes(video):
    index = subprocess.check_output(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_packets",
         "-show_entries", "packet=data_hash", "-show_data_hash", "sha256", "-of", "json", video],
    )
    return [packet["data_hash"] for packet in json.loads(index)["packets"]]


def encode_final(frames, source, suffix="", rate=("-qp", "18"), phase=7):
    # Select the complete GOP starting at the forced second IDR. That GOP
    # has strict CABAC tails on the pinned x264 version without bit edits.
    encode(frames[:FRAME_SIZE] * phase + frames, source, "-force_key_frames", f"expr:eq(n,{phase})",
           "-forced-idr", "1", "-movflags", "+faststart", params=PARAMS + suffix, rate=rate)


def select_gop(source, output, count, phase=7):
    # The fractional timestamp is rounded upward to select the second IDR.
    start = f"{(phase + 0.00001) / 30:.6f}"
    ffmpeg("-ss", start, "-i", source, "-map", "0:v:0", "-c:v", "copy",
           "-movflags", "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0",
           output)
    original = packet_hashes(source)[-count:]
    assert packet_hashes(output) == original
    return original


def with_residual(frames, side, spread, magnitude, locations=((80, 64),)):
    # Add a checkerboard residual to the specified B-only source patches.
    patched = bytearray(frames)
    for left, top in locations:
        for offset, width, _, subsampling in PLANES:
            for y in range(top // subsampling, (top + side) // subsampling):
                for x in range(left // subsampling, (left + side) // subsampling):
                    index = FRAME_SIZE + offset + y * width + x
                    sign = 1 if (x // spread + y // spread) % 2 else -1
                    patched[index] = min(255, max(0, patched[index] + sign * magnitude))
    return patched


def write_references(output, count):
    visible = decode(output)
    coded = decode(output, "-apply_cropping", "0")
    unfiltered = decode(output, "-skip_loop_filter", "noref")
    assert len(visible) == len(unfiltered) == count * FRAME_SIZE
    assert len(coded) == count * CODED_SIZE
    output.with_suffix(".yuv").write_bytes(visible)
    output.with_name(output.stem + "-coded.yuv").write_bytes(coded)
    output.with_name(output.stem + "-unfiltered.yuv").write_bytes(unfiltered)


def generate_variable_qp(frames, scratch, dest):
    # AQ in CRF mode creates native per-MB deltas. Rebuild the B source
    # from this mode's decoded anchors so the introduced variation stays local.
    suffix = ":mbtree=0:aq-mode=1:aq-strength=1:rc-lookahead=0:zones=0,7,q=16/9,9,q=19"
    rate = ("-crf", "18")
    seed, seed_gop = scratch / "aq-source.mp4", scratch / "aq-seed.mp4"
    encode_final(frames, seed, suffix, rate)
    original_packets = select_gop(seed, seed_gop, 3)
    anchor_planes = decode(seed_gop)
    past, future = anchor_planes[:FRAME_SIZE], anchor_planes[-FRAME_SIZE:]
    source = frames[:FRAME_SIZE] + checkerboard(past, future) + frames[2 * FRAME_SIZE:]
    patches = ((80, 64), (96, 64), (240, 128), (384, 144))
    patched = with_residual(source, 4, 1, 24, patches)
    encoded, three = scratch / "aq-final.mp4", scratch / "aq-three.mp4"
    encode_final(patched, encoded, suffix, rate)
    packets = select_gop(encoded, three, 3)
    assert packets[:2] == original_packets[:2] and packets[2] != original_packets[2]

    encoded, output = scratch / "aq-four.mp4", dest / "residual-b-qp.mp4"
    encode_final(patched + future, encoded, suffix + "/10,10,q=26", rate)
    assert select_gop(encoded, output, 4)[:3] == packets
    write_references(output, 4)


def with_bi_tile(frames, earlier, later, l1_weights, tile=(0, 0)):
    patched = bytearray(frames)
    left, top = tile
    for frame, weight in enumerate(l1_weights, 1):
        for offset, width, _, subsampling in PLANES:
            for y in range(top // subsampling, (top + 16) // subsampling):
                for x in range(left // subsampling, (left + 16) // subsampling):
                    index = offset + y * width + x
                    patched[frame * FRAME_SIZE + index] = (
                        (64 - weight) * earlier[index] + weight * later[index] + 32
                    ) // 64
    return patched


def generate_midpoint_bi(frames, scratch, dest):
    for name, weightb in (("bi-unweighted", 0), ("bi-midpoint", 1)):
        suffix = f":weightb={weightb}"
        source, calibration = scratch / (name + "-cal-source.mp4"), scratch / (name + "-cal.mp4")
        encode_final(frames, source, suffix)
        packets = select_gop(source, calibration, 3)
        anchors = decode(calibration)
        past, future = anchors[:FRAME_SIZE], anchors[-FRAME_SIZE:]
        patched = with_bi_tile(frames, past, future, (32,))
        source, output = scratch / (name + "-source.mp4"), dest / (name + ".mp4")
        encode_final(patched + future, source, suffix + ":pbratio=8:zones=8,8,q=0/10,10,q=31")
        assert select_gop(source, output, 4)[:2] == packets[:2]
        write_references(output, 4)


def with_split_tiles(frames, past, future, tiles, b_frames):
    # One half matches L1, the other the rounded average of both anchors.
    patched = bytearray(frames)
    for frame in range(1, b_frames + 1):
        for left, top, horizontal in tiles:
            for offset, width, _, subsampling in PLANES:
                edge = 16 // subsampling
                for y in range(top // subsampling, top // subsampling + edge):
                    for x in range(left // subsampling, left // subsampling + edge):
                        pos = offset + y * width + x
                        first = ((y if horizontal else x) * subsampling) % 16 < 8
                        value = future[pos] if first else (past[pos] + future[pos] + 1) // 2
                        patched[frame * FRAME_SIZE + pos] = value
    return patched


def generate_nonmidpoint(frames, scratch, dest, name, phase, suffix, tile, split=False):
    frames = frames[:2 * FRAME_SIZE] + frames[FRAME_SIZE:]
    suffix += ":bframes=2:weightb=1"
    source = scratch / (name + "-cal-source.mp4")
    calibration = scratch / (name + "-cal.mp4")
    encode_final(frames, source, suffix, phase=phase)
    packets = select_gop(source, calibration, 4, phase)
    anchors = decode(calibration)
    past, future = anchors[:FRAME_SIZE], anchors[-FRAME_SIZE:]
    if split:
        patched = with_split_tiles(frames, past, future, ((tile[0], tile[1], False),), 2)
    else:
        patched = with_bi_tile(frames, past, future, (21, 42), tile)
    source, output = scratch / (name + "-source.mp4"), dest / (name + ".mp4")
    encode_final(patched, source, suffix, phase=phase)
    native_packets = select_gop(source, output, 4, phase)
    assert native_packets[:2] == packets[:2]
    write_references(output, 4)

    # A separate oracle disables only weighted_bipred_idc in this pinned
    # fixture's avcC PPS. Every packet remains byte-identical.
    control = scratch / (name + "-equal.mp4")
    original = output.read_bytes()
    weighted_pps = bytes.fromhex("68ee823cb0")
    assert original.count(weighted_pps) == 1
    control.write_bytes(original.replace(weighted_pps, bytes.fromhex("68ee023cb0")))
    assert packet_hashes(control) == native_packets
    (dest / (name + "-equal.yuv")).write_bytes(decode(control))


def generate_spatial_pan(frames, scratch, dest):
    suffix = ":direct=spatial"
    source, calibration = scratch / "spatial-cal-source.mp4", scratch / "spatial-cal.mp4"
    encode_final(frames, source, suffix)
    select_gop(source, calibration, 3)
    past = decode(calibration)[:FRAME_SIZE]
    moving = frames[:FRAME_SIZE] + pan(past, 2) + pan(past, 4)
    moving = with_residual(moving, 4, 1, 24, ((128, 64),))
    source, three = scratch / "spatial-three-source.mp4", scratch / "spatial-three.mp4"
    encode_final(moving, source, suffix)
    packets = select_gop(source, three, 3)
    future = decode(three)[-FRAME_SIZE:]

    source, output = scratch / "spatial-pan-source.mp4", dest / "spatial-pan.mp4"
    suffix += ":pbratio=8:zones=8,8,q=0/10,10,q=31"
    encode_final(moving + future, source, suffix)
    assert select_gop(source, output, 4)[:3] == packets
    write_references(output, 4)


def generate_spatial_quadrants(frames, scratch, dest):
    suffix = ":direct=spatial:partitions=p8x8,p4x4"
    source, calibration = scratch / "quad-cal-source.mp4", scratch / "quad-cal.mp4"
    encode_final(frames, source, suffix)
    select_gop(source, calibration, 3)
    past = decode(calibration)[:FRAME_SIZE]
    middle, future = pan(past, 2), pan(past, 4)
    # Leave the top-left 8x8 at MB (6,2) stationary in B and future P.
    # x264 can partition the co-located P and signal different MVs there.
    for offset, width, _, subsampling in PLANES:
        left, top, edge = 96 // subsampling, 32 // subsampling, 8 // subsampling
        for y in range(top, top + edge):
            start = offset + y * width + left
            middle[start:start + edge] = future[start:start + edge] = past[start:start + edge]
    source, output = scratch / "quad-source.mp4", dest / "spatial-quadrants.mp4"
    encode_final(frames[:FRAME_SIZE] + middle + future, source, suffix)
    select_gop(source, output, 3)
    write_references(output, 3)


def generate_unweighted_splits(frames, scratch, dest):
    suffix = ":partitions=b8x8"
    source, calibration = scratch / "split-cal-source.mp4", scratch / "split-cal.mp4"
    encode_final(frames, source, suffix)
    anchor_packets = select_gop(source, calibration, 3)
    anchors = decode(calibration)
    past, future = anchors[:FRAME_SIZE], anchors[-FRAME_SIZE:]
    patched = with_split_tiles(frames, past, future, ((16, 0, False), (0, 16, True)), 1)
    source, three = scratch / "split-three-source.mp4", scratch / "split-three.mp4"
    encode_final(patched, source, suffix)
    packets = select_gop(source, three, 3)
    assert packets[:2] == anchor_packets[:2]

    source, output = scratch / "split-unweighted-source.mp4", dest / "split-unweighted.mp4"
    suffix += ":pbratio=8:zones=8,8,q=0/10,10,q=31"
    encode_final(patched + decode(three)[-FRAME_SIZE:], source, suffix)
    assert select_gop(source, output, 4)[:3] == packets
    write_references(output, 4)


def generate_sub8(frames, scratch, dest, name, tiles, spatial=False):
    suffix = ":partitions=b8x8" + (":direct=spatial" if spatial else "")
    source, calibration = scratch / (name + "-cal-source.mp4"), scratch / (name + "-cal.mp4")
    encode_final(frames, source, suffix)
    anchor_packets = select_gop(source, calibration, 3)
    anchors = decode(calibration)
    past, future = anchors[:FRAME_SIZE], anchors[-FRAME_SIZE:]
    patched = bytearray(frames)
    # The four quadrants of each tile match L0, L1, L1, and the average.
    for left, top in tiles:
        for offset, width, _, subsampling in PLANES:
            edge, half = 16 // subsampling, 8 // subsampling
            for y in range(edge):
                for x in range(edge):
                    pos = offset + (top // subsampling + y) * width + left // subsampling + x
                    if y < half and x < half:
                        value = past[pos]
                    elif y >= half and x >= half:
                        value = (past[pos] + future[pos] + 1) // 2
                    else:
                        value = future[pos]
                    patched[FRAME_SIZE + pos] = value

    source, three = scratch / (name + "-three-source.mp4"), scratch / (name + "-three.mp4")
    output = dest / (name + ".mp4")
    selected = three if spatial else output
    encode_final(patched, source, suffix)
    packets = select_gop(source, selected, 3)
    assert packets[:2] == anchor_packets[:2]
    if spatial:
        source = scratch / (name + "-four-source.mp4")
        suffix += ":pbratio=8:zones=8,8,q=0/10,10,q=31"
        encode_final(patched + decode(three)[-FRAME_SIZE:], source, suffix)
        assert select_gop(source, output, 4)[:3] == packets
    write_references(output, 4 if spatial else 3)


def generate_intra(frames, scratch, dest, later, control_packets):
    # Introduce new texture only in the middle picture. A diagonal ramp
    # selects I4 or I16 depending on allowed partitions. A checkerboard
    # elsewhere selects I8 when the encoder can choose it.
    for name, partitions in (("intra-nxn", "i4x4,i8x8"), ("intra-i16", "none")):
        patched = bytearray(frames)
        for offset, width, _, subsampling in PLANES:
            edge = 16 // subsampling
            for y in range(edge):
                for x in range(edge, 2 * edge):
                    index = FRAME_SIZE + offset + y * width + x
                    patched[index] = 35 + (x * 3 + y * 7 + offset) % 181
            if name == "intra-nxn":
                for y in range(2 * edge, 3 * edge):
                    for x in range(6 * edge, 7 * edge):
                        index = FRAME_SIZE + offset + y * width + x
                        patched[index] = 64 + 96 * ((x // 4 + y // 4) % 2)

        source, output = scratch / (name + "-source.mp4"), dest / (name + ".mp4")
        suffix = f":partitions={partitions}:pbratio=8:zones=8,8,q=0/10,10,q=31"
        encode_final(patched + later, source, suffix)
        packets = select_gop(source, output, 4)
        assert packets[:2] == control_packets[:2] and packets[3] == control_packets[3]
        assert packets[2] != control_packets[2]
        write_references(output, 4)


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="nico-avc-b-") as tmp:
        scratch = Path(tmp)
        frames = pictures(scratch)
        first_source, first_gop = scratch / "base-source.mp4", scratch / "base.mp4"
        encode_final(frames, first_source)
        first_packets = select_gop(first_source, first_gop, 3)
        later = decode(first_gop)[-FRAME_SIZE:]

        # The appended P repeats the later anchor. This zone selection
        # produces a strict native CABAC tail for that P on x264 r3108.
        suffix = ":pbratio=8:zones=8,8,q=0/10,10,q=31"
        source, output = scratch / "four-source.mp4", dest / "explicit-b.mp4"
        encode_final(frames + later, source, suffix)
        control_packets = select_gop(source, output, 4)
        assert control_packets[:3] == first_packets
        write_references(output, 4)

        for name, side, spread, magnitude in (
            ("residual-b-4x4", 4, 1, 24),
            ("residual-b-8x8", 16, 2, 12),
        ):
            source, output = scratch / (name + "-source.mp4"), dest / (name + ".mp4")
            encode_final(with_residual(frames, side, spread, magnitude) + later, source, suffix)
            packets = select_gop(source, output, 4)
            assert [packets[i] == control_packets[i] for i in range(4)] == [True, True, False, True]
            write_references(output, 4)
        generate_variable_qp(frames, scratch, dest)
        generate_midpoint_bi(frames, scratch, dest)
        generate_nonmidpoint(frames, scratch, dest, "bi-nonmidpoint", 8, "", (0, 0))
        generate_spatial_pan(frames, scratch, dest)
        generate_spatial_quadrants(frames, scratch, dest)
        generate_nonmidpoint(frames, scratch, dest, "spatial-weighted", 7, ":direct=spatial", (112, 0))
        generate_unweighted_splits(frames, scratch, dest)
        generate_nonmidpoint(frames, scratch, dest, "split-weighted", 7, ":partitions=b8x8", (48, 0), split=True)
        generate_sub8(frames, scratch, dest, "sub8-explicit-4x4", ((16, 0),))
        generate_sub8(frames, scratch, dest, "sub8-explicit-8x8", ((48, 0),))
        generate_sub8(frames, scratch, dest, "sub8-spatial", ((0, 0), (16, 0)), spatial=True)
        generate_intra(frames, scratch, dest, later, control_packets)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
