"""Generate three native four-reference GOPs with 3.2 seconds of stereo AAC."""

import argparse
import importlib.util
from pathlib import Path
import re
import tempfile

from generate_360p import mux


GOP_FRAMES = 32
GOP_COUNT = 3
PREROLL_FRAMES = 7


def annexb_units(data):
    return [unit for unit in re.split(rb"\x00\x00(?:\x00)?\x01", data)[1:] if unit]


def video_fixture(references):
    generator = Path(__file__).resolve().parents[3] / "modules/media/testdata/avc_cabac_fourref/generate.py"
    spec = importlib.util.spec_from_file_location("fourref_fixture", generator)
    fourref = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(fourref)

    fourref.generate(references)
    visible = (references / "fourref_wrap.yuv").read_bytes()
    first = fourref.ffmpeg("-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-frames:v", "1",
                          "-pix_fmt", "yuv420p", "-f", "rawvideo", "pipe:1")
    pictures = fourref.source_pictures(first, references / "fourref-input.264")
    # Use the original P5 input and fill the rest of each GOP with its reconstruction.
    size = fourref.VISIBLE
    pictures.append(visible[size:2 * size])
    pictures.extend([visible[5 * size:6 * size]] * (GOP_FRAMES - len(pictures)))

    # The stock x264 flush padding depends on the input index modulo 32.
    # Reuse the verified offset and force an IDR at each GOP boundary in one encode.
    zones = []
    for gop in range(GOP_COUNT):
        p5 = PREROLL_FRAMES + gop * GOP_FRAMES + 5
        zones.extend((f"{p5},{p5},q=18", f"{p5 + 1},{p5 + GOP_FRAMES - 6},q=31"))
    native = references / "fourref-native.264"
    fourref.ffmpeg("-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", "640x360", "-r", "30",
                   "-i", "pipe:0", "-c:v", "libx264", "-preset", "veryfast", "-profile:v",
                   "high", "-qp", "18", "-x264-params",
                   fourref.PARAMS.format(refs=4) + ":aud=1:zones=" + "/".join(zones),
                   "-force_key_frames",
                   f"expr:gte(n,{PREROLL_FRAMES})*not(mod(n-{PREROLL_FRAMES},{GOP_FRAMES}))",
                   "-forced-idr", "1", "-f", "h264", native,
                   data=first * PREROLL_FRAMES + b"".join(pictures) * GOP_COUNT)

    units = annexb_units(native.read_bytes())
    starts = [i for i, unit in enumerate(units) if unit[0] & 31 == 7]
    assert len(starts) == GOP_COUNT + 1 and units[starts[1] - 1][0] & 31 == 9
    kept = units[starts[1] - 1:]
    slices = [unit for unit in kept if unit[0] & 31 in (1, 5)]
    assert [unit[0] & 31 for unit in slices] == ([5] + [1] * (GOP_FRAMES - 1)) * GOP_COUNT
    assert sum(unit[0] & 31 == 9 for unit in kept) == len(slices)

    # Compare the full native reference-pressure P sequence in each GOP against
    # the independently checked four-reference fixture, including the frame_num wrap.
    original = fourref.ffmpeg("-i", references / "fourref_wrap.mp4", "-c:v", "copy",
                               "-bsf:v", "h264_mp4toannexb", "-f", "h264", "pipe:1")
    predicted = [unit for unit in annexb_units(original) if unit[0] & 31 == 1]
    assert len(predicted) == 17
    for start in range(0, len(slices), GOP_FRAMES):
        assert slices[start + 1:start + 18] == predicted

    # Trim the initial GOP at the next native IDR and move parameter sets to avcC.
    # Retain nominal 30 fps and the original AUD, SEI, and VCL bytes in the kept range.
    trimmed = references / "fourref-trimmed.264"
    trimmed.write_bytes(b"".join(b"\x00\x00\x00\x01" + unit for unit in kept))
    video = references / "fourref-sustained.mp4"
    fourref.ffmpeg("-framerate", "30", "-f", "h264", "-i", trimmed, "-c:v", "copy",
                   "-bsf:v", "filter_units=remove_types=7|8", "-movflags",
                   "empty_moov+default_base_moof+frag_every_frame", "-use_editlist", "0", video)
    roundtrip = fourref.ffmpeg("-i", video, "-c:v", "copy", "-bsf:v", "h264_mp4toannexb",
                               "-f", "h264", "pipe:1")
    assert [unit for unit in annexb_units(roundtrip) if unit[0] & 31 not in (7, 8)] == [
        unit for unit in kept if unit[0] & 31 not in (7, 8)
    ]
    return video


def generate(output, references):
    video = video_fixture(references)
    for rate, left, right in ((44100, 554, 880), (48000, 440, 660)):
        mux(video, output / str(rate), rate, left, right, frames=GOP_FRAMES * GOP_COUNT,
            segment_time=4)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, nargs="?",
                        default=Path(__file__).resolve().parent / "fourref")
    parser.add_argument("--references", type=Path)
    options = parser.parse_args()
    if options.references:
        generate(options.directory.resolve(), options.references.resolve())
    else:
        with tempfile.TemporaryDirectory() as scratch:
            generate(options.directory.resolve(), Path(scratch))


if __name__ == "__main__":
    main()
