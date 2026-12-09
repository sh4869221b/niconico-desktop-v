"""Package the verified reference-B video and synthetic stereo AAC for the player."""

import argparse
from hashlib import sha256
from pathlib import Path
import subprocess
import sys
import tempfile

from generate_360p import mux


def package(output, references, earlier_b=False):
    if earlier_b:
        name, frames = "b_earlier_l1.mp4", 8
        expected = "eeccdeb6473aad5a791688b9efffe6bd50af6d2ba17be015f1f5363a09d5ffa0"
    else:
        name, frames = "reference_b.mp4", 4
        expected = "df0803c9dae6a8436d5ba0000ef11364f3a2b129894c1c94d4ea96b759135563"
    source = references / name
    if sha256(source.read_bytes()).hexdigest() != expected:
        raise ValueError(f"Expected the published, unmodified {name}")
    for rate, left, right in ((44100, 554, 880), (48000, 440, 660)):
        # mux verifies every AVCC packet hash against the source.
        mux(source, output / str(rate), rate, left, right, frames=frames, signed_cts=True)


def main():
    here = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, nargs="?")
    parser.add_argument("--references", type=Path)
    parser.add_argument("--earlier-b", action="store_true")
    options = parser.parse_args()
    default = here / ("earlier-b" if options.earlier_b else "reference-b")
    output = (options.directory or default).resolve()
    if options.references:
        package(output, options.references.resolve(), options.earlier_b)
    else:
        generator = here.parents[2] / "modules/media/testdata/avc_access_unit/generate.py"
        with tempfile.TemporaryDirectory() as scratch:
            subprocess.run([sys.executable, "-B", generator, scratch], check=True)
            package(output, Path(scratch), options.earlier_b)


if __name__ == "__main__":
    main()
