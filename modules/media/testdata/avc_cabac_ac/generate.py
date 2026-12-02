"""Generate synthetic High CABAC I16 and P AC reference sequences offline."""

import argparse
import hashlib
from pathlib import Path
import re
import subprocess
import tempfile


PARAMS = ("threads=1:ref=1:bframes=0:cabac=1:8x8dct=1:partitions=none:"
          "weightp=0:no-deblock=1:keyint=90:scenecut=0:ipratio=1")
CASES = (
    ("single", 16, 16, 1, 8, False),
    ("left", 32, 16, 2, 14, False),
    ("top", 16, 32, 1, 8, False),
    ("left_motion", 32, 16, 2, 14, True),
    ("top_motion", 16, 32, 1, 8, True),
)
IDR_HASHES = {
    (16, 16): "7014e20fddcb38e191d501529c6683d0cc0238535d7fe040f2ffe0ce461029c9",
    (32, 16): "9c7e552e8b1a8925b38aa963b887a67529145a58585c3e6552d3935b82a1794a",
    (16, 32): "9d7e4136db6929cd98a9c729434e5e882e1e49440dded48fc9e1d0b2bf12d67b",
}
# Width, height, IDR bias/amplitude, P2 amplitude, changed macroblocks,
# and whether the P2 residual alternates by row. P1 moves diagonally in all cases.
GRIDS = (
    (32, 32, 1, 8, 4, (0,), False),
    (48, 16, 1, 8, 4, (0,), True),
    (16, 48, 2, 14, 4, (0,), True),
    (48, 32, 2, 8, 12, None, False),
    (32, 48, 2, 14, 12, None, False),
    (48, 48, 2, 24, 4, (8,), True),
)


def ffmpeg(*args, data=None):
    return subprocess.run(
        ["ffmpeg", "-loglevel", "error", "-nostdin", "-y", *args],
        input=data, stdout=subprocess.PIPE, check=True,
    ).stdout


def encode(data, width, height, path, params=PARAMS, rate=("-qp", "20")):
    ffmpeg("-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", f"{width}x{height}",
           "-r", "5", "-i", "pipe:0", "-c:v", "libx264", "-profile:v", "high",
           *rate, "-x264-params", params, "-f", "h264", path, data=data)


def decode(path, skip_loop_filter=None):
    options = () if skip_loop_filter is None else ("-skip_loop_filter", skip_loop_filter)
    return ffmpeg("-threads", "1", *options, "-i", path, "-pix_fmt", "yuv420p",
                  "-f", "rawvideo", "pipe:1")


def idr_source(width, height, bias, amplitude):
    return bytes(
        base + bias + (amplitude if y % 4 < 2 and (x // 4 + y // 4) % 3 == 0 else 0)
        for base, scale in ((100, 1), (127, 2), (130, 2))
        for y in range(height // scale) for x in range(width // scale)
    )


def motion_source(reference, width, height):
    # Shift along the shared-edge axis by two luma pixels, extending the edge.
    # Alternating columns give both luma and chroma nonzero AC after prediction.
    target = bytearray()
    offset = 0
    for scale in (1, 2, 2):
        w, h = width // scale, height // scale
        dx = 2 // scale if width == 32 else 0
        dy = 2 // scale if height == 32 else 0
        for y in range(h):
            for x in range(w):
                source = offset + min(h - 1, y + dy) * w + min(w - 1, x + dx)
                delta = (5 if x % 2 else -5) if (x // 4 + y // 4) % 3 != 2 else 0
                target.append(reference[source] + delta)
        offset += w * h
    return bytes(target)


def grid_source(reference, width, height, dx, dy, amplitude, changed_blocks, rows=False):
    # Offsets are in luma pixels. Bound taps to the plane and add alternating
    # residuals only in the selected macroblocks, in raster order.
    target = bytearray()
    offset = 0
    for scale in (1, 2, 2):
        w, h = width // scale, height // scale
        for y in range(h):
            for x in range(w):
                source_y = min(h - 1, max(0, y + dy // scale))
                source_x = min(w - 1, max(0, x + dx // scale))
                block = x * scale // 16 + (y * scale // 16) * (width // 16)
                delta = 0
                if block in changed_blocks and (x // 4 + y // 4) % 3 != 2:
                    delta = amplitude if (y if rows else x) % 2 else -amplitude
                target.append(reference[offset + source_y * w + source_x] + delta)
        offset += w * h
    return bytes(target)


def vcl(path):
    return [nal for nal in re.split(b"\x00\x00(?:\x00)?\x01", path.read_bytes())[1:]
            if nal and nal[0] & 31 in (1, 5)]


def mux(path, video):
    ffmpeg("-framerate", "5", "-f", "h264", "-i", path, "-c:v", "copy",
           "-bsf:v", "filter_units=remove_types=6|7|8|9", "-movflags",
           "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0", video)


def generate_grid(dest, path, width, height, bias, idr_amplitude, p2_amplitude,
                  changed_blocks, rows):
    name = f"grid_{width // 16}x{height // 16}"
    first = idr_source(width, height, bias, idr_amplitude)
    size = len(first)
    encode(first, width, height, path)
    idr = decode(path)
    units = vcl(path)

    all_blocks = range(width * height // 256)
    second = grid_source(idr, width, height, 2, 2, 5, all_blocks)
    encode(first + second, width, height, path)
    first_two = decode(path)
    assert len(first_two) == 2 * size and first_two[:size] == idr and vcl(path)[:1] == units
    units = vcl(path)
    p1 = first_two[size:]

    third = grid_source(p1, width, height, 0, 0, p2_amplitude,
                        all_blocks if changed_blocks is None else changed_blocks, rows)
    encode(first + second + third, width, height, path)
    first_three = decode(path)
    assert len(first_three) == 3 * size and first_three[:2 * size] == first_two
    assert vcl(path)[:2] == units
    units = vcl(path)
    p2 = first_three[2 * size:]

    encode(first + second + third + p2, width, height, path)
    assert [nal[0] & 31 for nal in vcl(path)] == [5, 1, 1, 1]
    assert vcl(path)[:3] == units
    video = dest / (name + ".mp4")
    mux(path, video)
    expected = decode(video)
    assert expected == first_three + p2
    (dest / (name + ".yuv")).write_bytes(expected)


def generate_dc_neighbors(dest, path):
    # Three neutral I16 blocks make both available DC flags zero at the last MB.
    intra = bytes(128 if x * scale < 16 or y * scale < 16 else value
                  for scale, value in ((1, 116), (2, 134), (2, 137))
                  for y in range(32 // scale) for x in range(32 // scale))
    first = idr_source(32, 32, 1, 8)
    encode(first, 32, 32, path)
    reference = decode(path)
    # A uniform chroma offset produces coded DC in both neighbours for P.
    predicted = reference[:1024] + bytes(value + 7 for value in reference[1024:])
    for name, frames in (("grid_i_dc", intra), ("grid_p_dc", first + predicted)):
        encode(frames, 32, 32, path)
        video = dest / (name + ".mp4")
        mux(path, video)
        pixels = decode(video)
        assert len(pixels) == len(frames) and pixels == decode(path)
        (dest / (name + ".yuv")).write_bytes(pixels)


def write_adaptive_qp_sequence(dest, path, name, width, height, params, rate, source, deblock):
    size = width * height * 3 // 2
    encode(source, width, height, path, params, rate)
    reconstructed = decode(path)
    assert len(reconstructed) == 3 * size
    units = vcl(path)
    p2 = reconstructed[2 * size:]
    # Feed the reconstructed P2 back so that the encoder emits a native skip P3.
    encode(source + p2, width, height, path, params, rate)
    assert [nal[0] & 31 for nal in vcl(path)] == [5, 1, 1, 1]
    assert vcl(path)[:3] == units
    video = dest / (name + ".mp4")
    mux(path, video)
    expected = decode(video)
    assert expected == reconstructed + p2
    (dest / (name + ".yuv")).write_bytes(expected)
    if deblock:
        # These controls decode the same bytes while disabling loop filtering.
        unfiltered = decode(video, "all")
        inter_unfiltered = decode(video, "nokey")
        assert expected[:size] != unfiltered[:size]
        assert expected[:size] == inter_unfiltered[:size]
        assert expected[size:2 * size] != inter_unfiltered[size:2 * size]
        (dest / (name + "_unfiltered.yuv")).write_bytes(unfiltered)
        (dest / (name + "_inter_unfiltered.yuv")).write_bytes(inter_unfiltered)


def generate_adaptive_qp(dest, path):
    cases = (
        ("aq_2x2", 32, 32, 19, 1, 2, 3, False),
        ("aq_deblock_2x3", 32, 48, 23, 1.3, 0, 5, True),
        ("aq_deblock_1x3", 16, 48, 23, 1.3, 2, 5, True),
    )
    amplitudes = (8, 18, 8, 18, 8, 8)
    for name, width, height, crf, strength, chroma_offset, stripe, deblock in cases:
        # Alternating texture energy gives x264's AQ different QPs by macroblock.
        first = bytes(
            base + 1 + (amplitudes[x * scale // 16 + (y * scale // 16) * (width // 16)]
                        if y % 4 < 2 and (x // 4 + y // 4) % 3 == 0 else 0)
            for base, scale in ((100, 1), (127, 2), (130, 2))
            for y in range(height // scale) for x in range(width // scale)
        )
        count = width * height // 256
        second = grid_source(first, width, height, 2, 0, stripe, range(count))
        third = grid_source(second, width, height, 0, 0, stripe, (count - 1,))
        source = first + second + third
        params = PARAMS.replace("no-deblock=1", "deblock=3,2") if deblock else PARAMS
        params += f":aq-mode=1:aq-strength={strength}:mbtree=0:chroma-qp-offset={chroma_offset}"
        rate = ("-crf", str(crf))
        write_adaptive_qp_sequence(dest, path, name, width, height, params, rate, source, deblock)


def generate_aq_skip(dest, path):
    width, height = 48, 32
    size = width * height * 3 // 2
    levels = (0, 17, -11, -16, 3, 7)
    first = bytearray()
    for plane, scale in enumerate((1, 2, 2)):
        for y in range(height // scale):
            for x in range(width // scale):
                block = x * scale // 16 + 3 * (y * scale // 16)
                delta = 1 + (5 + 9 * block) % 33
                active = x % 4 < 2 and (x // 4 + y // 4) % 3 == 0
                first.append(99 + 9 * plane + levels[block] + (delta if active else 0))

    def luma_patch(reference, blocks, increment):
        patched = bytearray(reference)
        for block in blocks:
            x, y = (block % 3) * 16, (block // 3) * 16
            for row in range(4):
                for col in range(row % 2, 4, 2):
                    patched[(y + row) * width + x + col] += increment
        return patched

    params = PARAMS + ":aq-mode=1:aq-strength=1:mbtree=0:rc-lookahead=0"
    rate = ("-crf", "21")
    encode(first, width, height, path, params, rate)
    idr = decode(path)
    second = luma_patch(idr, (0, 1, 3, 5), 6)
    encode(first + second, width, height, path, params, rate)
    first_two = decode(path)
    assert first_two[:size] == idr
    third = luma_patch(first_two[size:], (0,), 5)
    write_adaptive_qp_sequence(dest, path, "aq_skip_3x2", width, height, params, rate,
                               first + second + third, False)


def generate(dest):
    dest.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "encoded.h264"
        for name, width, height, bias, amplitude, motion in CASES:
            first = idr_source(width, height, bias, amplitude)
            encode(first, width, height, path)
            idr = decode(path)
            assert len(idr) == len(first)
            second = motion_source(idr, width, height) if motion else idr
            encode(first + second, width, height, path)
            native = decode(path)
            assert len(native) == 2 * len(idr) and native[:len(idr)] == idr
            assert (native[len(idr):] != idr) == motion
            units = [nal for nal in re.split(b"\x00\x00(?:\x00)?\x01", path.read_bytes())[1:]
                     if nal and nal[0] & 31 in (1, 5, 7, 8)]
            assert [nal[0] & 31 for nal in units] == [7, 8, 5, 1]
            assert hashlib.sha256(units[2]).hexdigest() == IDR_HASHES[width, height]

            # Preserve both native slices. Append a P2 referencing P1 with one
            # or two skip flags, terminate=1, the RBSP stop and zero alignment.
            skip = bytes.fromhex("fec0" if width * height == 256 else "fe60")
            if not motion:
                assert units[3] == bytes.fromhex("419a235f") + skip
            units.append(bytes.fromhex("419a435f") + skip)
            path.write_bytes(b"".join(b"\x00\x00\x00\x01" + nal for nal in units))
            video = dest / (name + ".mp4")
            mux(path, video)
            expected = decode(video)
            assert expected == native + native[len(idr):]
            (dest / (name + ".yuv")).write_bytes(expected)
        for grid in GRIDS:
            generate_grid(dest, path, *grid)
        generate_dc_neighbors(dest, path)
        generate_adaptive_qp(dest, path)
        generate_aq_skip(dest, path)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    generate(parser.parse_args().directory)
