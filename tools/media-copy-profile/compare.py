#!/usr/bin/env python3
"""Compare pre-copy and owned payload demuxing on synthetic Linux fixtures."""
from argparse import ArgumentParser
from io import BytesIO
from pathlib import Path
from statistics import median
from tempfile import TemporaryDirectory
import os
import struct
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parents[2]
PROBE = Path(__file__).with_name("probe.v")
BEFORE_COPY = "43aab8e2d4f792409a866f109a3d7831e788f780"
COUNT = 256
WORKLOADS = (("1 MiB packed", 4096, 0),
             ("8 MiB packed", 32768, 0),
             ("1 MiB plus 4 MiB padding", 4096, 4 << 20))
SCENARIOS = (("views, source rooted", "before", "keep"),
             ("copies, source rooted", "after", "keep"),
             ("copies, source released", "after", "drop"))


def words(*values):
    return struct.pack(f">{len(values)}I", *values)


def box(kind, *parts):
    return words(8 + sum(map(len, parts))) + kind + b"".join(parts)


def write_fragment(path, size, padding):
    tfhd = box(b"tfhd", words(0x020018, 1, 1024, size))
    tfdt = box(b"tfdt", words(0, 0))
    mfhd = box(b"mfhd", words(0, 1))

    def moof(offset):
        return box(b"moof", mfhd, box(b"traf", tfhd, tfdt, box(b"trun", words(1, COUNT, offset))))

    fragment = moof(len(moof(0)) + 8)
    with path.open("wb") as stream:
        stream.write(fragment)
        stream.write(words(8 + COUNT * size + padding) + b"mdat")
        for row in range(COUNT):
            stream.write(bytes([row % 251 + 1]) * size)
        if padding:
            stream.write(b"\x5a" * padding)


def build(v, modules, output, env):
    subprocess.run([v, "-prod", "-cc", "gcc", "-path",
                    f"{modules}|@vlib|@vmodules", "-o", output, PROBE],
                   cwd=ROOT, env=env, check=True)


def run(binary, fixture, size, source_mode, env):
    output = subprocess.check_output([binary, fixture, str(COUNT), str(size), source_mode,
                                      str(fixture.stat().st_size)], env=env, text=True, timeout=30)
    input_bytes, joint_bytes, retained_bytes, rss_kib, demux_ns = map(int, output.split())
    return input_bytes, joint_bytes, retained_bytes, rss_kib * 1024, demux_ns


def measure(work, binaries, trials, env):
    fixture = work / "sample.m4s"
    for workload, size, padding in WORKLOADS:
        write_fragment(fixture, size, padding)
        observations = {name: [] for name, _, _ in SCENARIOS}
        for trial in range(trials):
            order = SCENARIOS if trial % 2 == 0 else reversed(SCENARIOS)
            for name, binary, mode in order:
                observations[name].append(run(binaries[binary], fixture, size, mode, env))
        for name, runs in observations.items():
            low, joint, retained, peak, duration = map(median, zip(*runs))
            print(f"{workload} | {name} | input {low / 2**20:.3f} MiB | "
                  f"joint {joint / 2**20:.3f} MiB | retained {retained / 2**20:.3f} MiB | "
                  f"peak RSS {peak / 2**20:.3f} MiB | demux {duration / 1e6:.3f} ms")


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--v", required=True, type=Path)
    parser.add_argument("--trials", type=int, default=6)
    args = parser.parse_args()
    if args.trials < 4 or args.trials % 2:
        parser.error("Use an even number of trials, at least four.")

    with TemporaryDirectory(prefix="nico-media-copy-") as directory:
        work = Path(directory)
        env = dict(os.environ, VMODULES=str(work / "vmodules"))
        env.pop("GC_ALL_INTERIOR_POINTERS", None)
        archive = subprocess.check_output(["git", "archive", BEFORE_COPY, "modules/media"], cwd=ROOT)
        with tarfile.open(fileobj=BytesIO(archive)) as snapshot:
            snapshot.extractall(work, filter="data")
        binaries = {label: work / label for label in ("before", "after")}
        build(args.v.resolve(), work / "modules", binaries["before"], env)
        build(args.v.resolve(), ROOT / "modules", binaries["after"], env)
        measure(work, binaries, args.trials, env)


if __name__ == "__main__":
    main()
