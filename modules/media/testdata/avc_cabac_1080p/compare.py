"""Repeat independent warmed 1-core runs, alternating executable order."""

import argparse
import csv
import json
import os
from pathlib import Path
import re
from statistics import median
import subprocess


def picture_types(video):
    output = subprocess.check_output(
        ["ffprobe", "-v", "error", "-select_streams", "v:0",
         "-show_entries", "frame=pts,pict_type", "-of", "csv=p=0", video],
        text=True,
    )
    return {int(row[0]): row[1] for row in csv.reader(output.splitlines()) if row}


def measure(executable, video, core, types):
    output = subprocess.check_output(
        ["taskset", "-c", core, executable, video, "final"],
        text=True,
        env={**os.environ, "NICO_AVC_BENCH_FRAME_TRACE": str(int(types is not None))},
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
    result = {
        "wall_ms": median(float(w) for _, w, _ in runs),
        "cpu_ms": median(float(c) for _, _, c in runs),
        "p50_ms": float(frames[1]),
        "p95_ms": float(frames[2]),
        "max_ms": float(frames[3]),
        "slow_frames": int(frames[4]),
        "rss_kib": int(rss[1]),
    }
    if types is not None:
        samples = re.findall(r"^frame (-?\d+) (\d+)$", output, re.MULTILINE)
        if len(samples) != 60 or set(types) != {int(pts) for pts, _ in samples}:
            raise ValueError(f"FFprobe and decoder timings disagree on frame PTS: {output}")
        result["picture_ms"] = {}
        for kind in ("I", "P", "B"):
            values = sorted(int(ns) / 1_000_000 for pts, ns in samples if types[int(pts)] == kind)
            if values:
                result["picture_ms"][kind] = {
                    "count": len(values),
                    "p50": median(values),
                    "p95": values[(len(values) * 95 + 99) // 100 - 1],
                    "max": values[-1],
                }
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("fixtures", type=Path)
    parser.add_argument("--core", default="0")
    parser.add_argument("--pairs", type=int, default=6)
    parser.add_argument("--clip", choices=("low", "medium"), action="append")
    parser.add_argument("--picture-types", action="store_true", help="report I/P/B timing using FFprobe PTS")
    parser.add_argument(
        "--interleave-control",
        action="store_true",
        help="alternate same-binary control pairs with before/after pairs",
    )
    args = parser.parse_args()
    if args.pairs < 2:
        parser.error("at least two pairs are required")
    before, after = args.before.resolve(), args.after.resolve()
    clips = args.clip or ("low", "medium")
    types_by_clip = {
        clip: picture_types(args.fixtures / f"{clip}.mp4") if args.picture_types else None
        for clip in clips
    }
    for pair in range(args.pairs):
        for clip in clips:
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
                    result = measure(executable, args.fixtures / f"{clip}.mp4", args.core, types_by_clip[clip])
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
