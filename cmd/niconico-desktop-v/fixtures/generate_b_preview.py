"""Mux untouched native x264 residual B access units with synthetic stereo AAC."""

import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

from generate_360p import mux


def generate(output, references):
    generator = Path(__file__).resolve().parents[3] / "modules/media/testdata/avc_cabac_b/generate.py"
    subprocess.run([sys.executable, "-B", generator, references], check=True)
    for name, rate, left, right in (("residual-b-8x8", 44100, 554, 880),
                                    ("residual-b-qp", 48000, 440, 660)):
        mux(references / f"{name}.mp4", output / str(rate), rate, left, right, frames=4,
            signed_cts=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, nargs="?",
                        default=Path(__file__).resolve().parent / "b-preview")
    parser.add_argument("--references", type=Path)
    options = parser.parse_args()
    if options.references:
        generate(options.directory.resolve(), options.references.resolve())
    else:
        with tempfile.TemporaryDirectory() as scratch:
            generate(options.directory.resolve(), Path(scratch))


if __name__ == "__main__":
    main()
