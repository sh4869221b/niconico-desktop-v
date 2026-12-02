"""Mux the stock x264 two-reference test clips with independent stereo AAC."""

import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

from generate_360p import mux


def generate(output, references):
    generator = Path(__file__).resolve().parents[3] / "modules/media/testdata/avc_cabac_multiref/generate.py"
    subprocess.run([sys.executable, "-B", generator, references], check=True)
    # Keep the source frame rate and all VCL packets. The worker's frame_num
    # wrap fixture includes its original all-skip tail.
    mux(references / "weighted.mp4", output / "44100", 44100, 554, 880, frames=4)
    mux(references / "wrap.mp4", output / "48000", 48000, 440, 660, frames=18)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, nargs="?",
                        default=Path(__file__).resolve().parent / "multiref")
    parser.add_argument("--references", type=Path)
    options = parser.parse_args()
    if options.references:
        generate(options.directory.resolve(), options.references.resolve())
    else:
        with tempfile.TemporaryDirectory() as scratch:
            generate(options.directory.resolve(), Path(scratch))


if __name__ == "__main__":
    main()
