"""Repeat independent warmed 1-core runs, alternating executable order."""

import argparse
import json
from pathlib import Path
import re
from statistics import median
import subprocess


def measure(executable, video, core):
    output = subprocess.check_output(
        ["taskset", "-c", core, executable, video, "final"], text=True
    )
    runs = re.findall(r"(\d+) frames, wall ([\d.]+) ms, CPU ([\d.]+) ms", output)
    frames = re.search(
        r"p50 ([\d.]+), p95 ([\d.]+), max ([\d.]+), over 1/30s (\d+)/(\d+)", output
    )
    rss = re.search(r"VmHWM:\s*(\d+) kB", output)
    if len(runs) != 3 or any(int(n) != 20 for n, _, _ in runs):
        raise ValueError(f"expected three measured runs of 20 frames: {output}")
    if not frames or not rss or int(frames[5]) != 60:
        raise ValueError(f"expected timings for 60 frames and peak RSS: {output}")
    return {
        "wall_ms": median(float(w) for _, w, _ in runs),
        "cpu_ms": median(float(c) for _, _, c in runs),
        "p50_ms": float(frames[1]),
        "p95_ms": float(frames[2]),
        "max_ms": float(frames[3]),
        "slow_frames": int(frames[4]),
        "rss_kib": int(rss[1]),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("fixtures", type=Path)
    parser.add_argument("--core", default="0")
    parser.add_argument("--pairs", type=int, default=6)
    parser.add_argument(
        "--interleave-control",
        action="store_true",
        help="alternate same-binary control pairs with before/after pairs",
    )
    args = parser.parse_args()
    if args.pairs < 2:
        parser.error("at least two pairs are required")
    before, after = args.before.resolve(), args.after.resolve()
    for pair in range(args.pairs):
        for clip in ("low", "medium"):
            conditions = [("candidate", after)]
            if args.interleave_control:
                conditions.insert(0, ("control", before))
                if (pair + (clip == "medium")) % 2:
                    conditions.reverse()
            for condition, second in conditions:
                commands = [("A", before), ("B", second)]
                if pair % 2:
                    commands.reverse()
                for side, executable in commands:
                    result = measure(executable, args.fixtures / f"{clip}.mp4", args.core)
                    record = {
                        "pair": pair + 1,
                        "clip": clip,
                        "condition": condition,
                        "side": side,
                        **result,
                    }
                    print(json.dumps(record), flush=True)


if __name__ == "__main__":
    main()
