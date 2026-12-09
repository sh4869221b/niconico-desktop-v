"""Add coarse profiling timers to an isolated source tree."""

import re
import sys
from pathlib import Path

if len(sys.argv) != 4:
    raise SystemExit("usage: stages.py <isolated-source-tree> <bench.v> <instrumented-bench.v>")

source = Path(sys.argv[1]) / "modules" / "media"
bench = Path(sys.argv[2])
output = Path(sys.argv[3])
probe = source / "avc_probe.v"
if probe.exists():
    raise SystemExit("the source tree already contains profiling instrumentation")


def add_timer(file, names):
    path = source / file
    text = path.read_text()
    for signature, phase in names:
        pattern = re.compile(r"^fn " + re.escape(signature) + r"[^{]*\{\n", re.MULTILINE)

        def inject(match):
            return (match[0] + "\tprobe_start := time.sys_mono_now()\n"
                    f"\tdefer {{\n\t\tavc_probe_add({phase}, probe_start)\n\t}}\n")

        text, matches = pattern.subn(inject, text)
        assert matches == 1, (file, signature, matches)
    path.write_text(text.replace("module media\n", "module media\n\nimport time\n", 1))


def change(file, old, new, count=1):
    path = source / file
    text = path.read_text()
    assert text.count(old) == count, (file, old, text.count(old))
    path.write_text(text.replace(old, new))


def time_segment(file, start, end, phase, indent, label="stage", count=1):
    change(file, indent + start, indent + f"probe_{label} := time.sys_mono_now()\n" + indent + start, count)
    change(file, indent + end, indent + f"avc_probe_add({phase}, probe_{label})\n" + indent + end, count)


for file, mb, recon in [
    ("avc_cabac_i.v", "avc_cabac_i16_macroblock", "(mb AvcCabacI16Macroblock) reconstruct"),
    ("avc_cabac_i4.v", "avc_cabac_i4_macroblock", "(mb AvcCabacI4Macroblock) reconstruct"),
    ("avc_cabac_i8.v", "avc_cabac_i8_macroblock", "(mb AvcCabacI8Macroblock) reconstruct"),
]:
    add_timer(file, [(mb, 0), (recon, 1)])
add_timer("avc_cabac_p.v", [("avc_cabac_p_macroblock", 0)])
add_timer("avc_cabac_picture.v", [("(res AvcCabacInterResidual) reconstruct", 1)])
add_timer("avc_deblock.v", [("(filter AvcDeblock) plane", 3)])
add_timer("avc_inter.v", [("(frame VideoFrame) cropped", 4)])
time_segment("avc_cabac_picture.v", "for index in 0 .. mb.part_count {",
             "mb.AvcCabacInterResidual.reconstruct", 2, "\t\t\t", "motion")
change("avc_cabac_b.v", "module media\n", "module media\n\nimport time\n")
time_segment("avc_cabac_b.v", "mb_type := models.b_mode", "if intra != .none {", 0, "\t\t", "type")
time_segment("avc_cabac_b.v", "partitions := models.b_partitions", "qp = avc_qp_after_delta(qp, res.qp_delta)",
             0, "\t\t\t", "syntax")
time_segment("avc_cabac_b.v", "predictions := avc_b_partition_predictions", "res.reconstruct",
             2, "\t\t\t", "motion")
for geometry in ["width, height", "sps.mb_width, sps.mb_height"]:
    start = f"\tmut y := avc_plane({geometry}, 16)"
    change("avc_cabac_picture.v", start, "\tprobe_alloc := time.sys_mono_now()\n" + start)
stop = "\tfor pos in 0 .. blocks {"
change("avc_cabac_picture.v", stop, "\tavc_probe_add(5, probe_alloc)\n" + stop, 2)
time_segment("avc_cabac_b.v", "mut y := avc_plane(", "for pos in 0 .. blocks {",
             5, "\t", "alloc")
probe.write_text("""module media

import time

__global (
    // Syntax, reconstruction, motion, deblock, crop, and picture buffers.
    probe_stages [6]u64
)

fn avc_probe_add(phase int, start u64) {
    probe_stages[phase] += time.sys_mono_now() - start
}

pub fn avc_probe_reset() {
    probe_stages = [6]u64{}
}

pub fn avc_probe_print() {
    println('stages_ns ${probe_stages}')
}
""")
text = bench.read_text()
watch = "\t\twatch := time.new_stopwatch()"
summary = "\t\t\tprintln('${samples.len} frames"
assert text.count(watch) == 1 and text.count(summary) == 1
text = text.replace(watch, "\t\tmedia.avc_probe_reset()\n" + watch)
text = text.replace(summary, "\t\t\tmedia.avc_probe_print()\n" + summary)
output.write_text(text)
