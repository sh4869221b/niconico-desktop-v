"""Package the verified reference-B video and synthetic stereo AAC for the player."""

import argparse
from hashlib import sha256
from pathlib import Path
import subprocess
import sys
import tempfile

from generate_360p import mux


def package(output, references):
    source = references / "reference_b.mp4"
    expected = "df0803c9dae6a8436d5ba0000ef11364f3a2b129894c1c94d4ea96b759135563"
    if sha256(source.read_bytes()).hexdigest() != expected:
        raise ValueError("Expected the published, unmodified reference_b.mp4")
    for rate, left, right in ((44100, 554, 880), (48000, 440, 660)):
        # mux verifies all four AVCC packet hashes against the source.
        mux(source, output / str(rate), rate, left, right, frames=4, signed_cts=True)


def main():
    here = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, nargs="?", default=here / "reference-b")
    parser.add_argument("--references", type=Path)
    options = parser.parse_args()
    output = options.directory.resolve()
    if options.references:
        package(output, options.references.resolve())
    else:
        generator = here.parents[2] / "modules/media/testdata/avc_access_unit/generate.py"
        with tempfile.TemporaryDirectory() as scratch:
            subprocess.run([sys.executable, "-B", generator, scratch], check=True)
            package(output, Path(scratch))


if __name__ == "__main__":
    main()
