#!/usr/bin/env python3
"""Build a disposable instrumented player and compare the fixed synthetic fixture."""
from argparse import ArgumentParser
from pathlib import Path
import json
import os
from shutil import copytree, copy
from statistics import median, quantiles
import subprocess
import tempfile

from alsa import paced_alsa

ROOT = Path(__file__).resolve().parents[2]
CMD = Path("cmd/niconico-desktop-v")
ACTIVE = 20
OVERLAY = ("overlay_total", "without-overlay", "full")
CONTRASTS = (
    OVERLAY,
    ("submit_caption", "bounds", "full"),
    ("measure_caption", "without-overlay", "bounds"),
    ("paint_list", "without-list", "without-overlay"),
    ("scene_and_present", "loop", "without-list"),
    ("pcm_output", "full", "pcm"),
    ("width_cache", "full", "width-cache"),
)


def replace(source, before, after):
    if source.count(before) != 1:
        raise ValueError(f"Expected one instrumentation point for {before!r}")
    return source.replace(before, after)


def instrument(build):
    main = build / CMD
    copy(Path(__file__).with_name("probe.v"), main / "perf_probe.v")
    player = main / "player.v"
    source = player.read_text()
    source = replace(source, "mut:\n\tframe         media.VideoFrame", "mut:\n\tperf PerfProbe\n\tframe         media.VideoFrame")
    source = replace(source, "mut view := &PlayerView{", "mut view := &PlayerView{\n\t\tperf: new_perf_probe()")
    source = replace(source, "view.load_comments(window, item)", "view.load_comments(window, item)\n\tview.perf_list(window)")
    source = replace(source, "clip := decode_demo_clip(rate) or {",
                     "started := time.sys_mono_now()\n\tcpu_started := perf_thread_cpu_ns()\n\tprintln('DECODE_START')\n\tflush_stdout()\n\tclip := decode_demo_clip(rate) or {")
    source = replace(source, "\n\tresult <- DecodeReady{\n\t\tgeneration: generation\n\t\tclip:",
                     "\n\tprintln('DECODE_END ${time.sys_mono_now() - started} ${perf_thread_cpu_ns() - cpu_started}')\n\tflush_stdout()\n\tresult <- DecodeReady{\n\t\tgeneration: generation\n\t\tclip:")
    source = replace(source, "if picture >= 0 && rect.width > 0 {",
                     "mode := view.perf.mode()\n\tif picture >= 0 && rect.width > 0 && mode != 'loop' {")
    source = replace(source, "draw_danmaku(window, rect, comment_frame.active)",
                     "draw_danmaku(window, rect, comment_frame.active, mut view.perf)")
    source = replace(source, "if !view.stopped && !ended {",
                     "if !view.stopped && !ended && mode in ['full', 'bounds', 'pcm', 'width-cache'] {")
    source = replace(source, "\n}\n\nfn (view &PlayerView) draw_still",
                     "\n\tview.perf_observe(window, clip, now, wall_now, comment_frame.active.len)\n}\n\nfn (view &PlayerView) draw_still")
    player.write_text(source)

    comments = main / "player_comments.v"
    source = comments.read_text()
    source = replace(source, "import gg", "import gg\nimport os")
    source = replace(source, "active []danmaku.ActiveComment) {",
                     "active []danmaku.ActiveComment, mut probe PerfProbe) {")
    source = replace(source, "g := window.get_ui().gg",
                     "g := window.get_ui().gg\n\tmeasure_only := probe.mode() == 'bounds'\n\tcache_width := probe.mode() == 'width-cache'")
    source = replace(source, "width := g.text_width(text)",
                     "width := if cache_width { probe.text_width(g, entry.lane, text, size) } else { g.text_width(text) }")
    source = replace(source, "\n\t\tg.draw_text_default(x, y, text)", "\n\t\tif !measure_only {\n\t\t\tg.draw_text_default(x, y, text)\n\t\t}")
    if "list.append_item(i.str()," in source:
        source = replace(source, "\tlist.adj_height = list.items.len * list.item_height", "")
        source = replace(source, "list.append_item(i.str(),", "list.add_item(i.str(),")
        source = replace(source, ", 0)\n\t}\n", ")\n\t}\n")
    source = replace(source, "list.add_item(i.str(), '${f64(comment.position_ms) / 1000:4.2f}  ${label}')",
                     """text := '${f64(comment.position_ms) / 1000:4.2f}  ${label}'
		if mode == 'batch' {
			list.append_item(i.str(), text, 0)
		} else {
			list.add_item(i.str(), text)
		}""")
    source = replace(source, "\tlist.adj_height = 0",
                     "\tlist.adj_height = 0\n\tmode := os.getenv('NICO_PERF_LIST_MODE')")
    source = replace(source, "\twindow.update_layout()",
                     "\tif mode == 'batch' {\n\t\tlist.adj_height = list.items.len * list.item_height\n\t}\n\twindow.update_layout()")
    comments.write_text(source)

    audio = main / "demo_audio.v"
    audio.write_text(replace(audio.read_text(), "import sokol.audio", "import os\n\timport sokol.audio")
                     .replace("fn (mut sink DemoAudio) start(clip DemoClip, position i64, volume int) string {\n\t$if demo_audio ? {",
                              "fn (mut sink DemoAudio) start(clip DemoClip, position i64, volume int) string {\n\t$if demo_audio ? {\n\t\tif os.getenv('NICO_PERF_PHASE') != 'pcm' { return 'PCM出力' }"))

    widget_root = build / "perf-modules/ui"
    listbox = widget_root / "listbox.v"
    listbox.write_text(replace(replace(listbox.read_text(), "import gg", "import gg\nimport os"),
                               "fn (mut lb ListBox) draw_device(mut d DrawDevice) {",
                               "fn (mut lb ListBox) draw_device(mut d DrawDevice) {\n\tif lb.id == 'player-comments' && os.getenv('NICO_PERF_PHASE') == 'without-list' { return }"))
    window = widget_root / "window.v"
    source = window.read_text()
    if "import os\n" not in source:
        source = replace(source, "import gg", "import gg\nimport os")
    source = replace(source,
                     "for mut child in children {\n\t\tchild.draw()\n\t}\n\n\tfor mut sw in w.subwindows {",
                     "if os.getenv('NICO_PERF_PHASE') != 'loop' {\n\t\tfor mut child in children {\n\t\t\tchild.draw()\n\t\t}\n\t}\n\n\tfor mut sw in w.subwindows {")
    window.write_text(source)


def build(args):
    source = ROOT
    name = "probe"
    build_root = Path(tempfile.mkdtemp(prefix=f"source-{name}-", dir=args.output))
    for directory in ("cmd", "modules"):
        copytree(source / directory, build_root / directory)
    copy(source / "v.mod", build_root)
    copytree(args.ui, build_root / "perf-modules/ui", ignore=lambda _, names: {".git"} & set(names))
    instrument(build_root)
    binary = args.output / name
    with (args.output / (name + ".log")).open("w") as log:
        subprocess.run([args.v, "-path", f"{build_root}/modules|{build_root}/perf-modules|@vlib|@vmodules",
                        "-cc", "gcc", "-d", "demo_audio", "-o", binary, CMD], cwd=build_root,
                       stdout=log, stderr=subprocess.STDOUT, check=True)
    return binary


def process_stats(pid):
    fields = Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1].split()
    status = Path(f"/proc/{pid}/status").read_text().splitlines()
    rss = next(int(line.split()[1]) for line in status if line.startswith("VmRSS:"))
    return (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK"), rss


def trial(binary, plan, order, audio_config, app_cpus):
    env = dict(os.environ, NICO_PERF_PLAN=",".join(plan), NICO_PERF_LIST=",".join(order),
               ALSA_CONFIG_PATH=str(audio_config))
    command = ["taskset", "--cpu-list", app_cpus] if app_cpus else []
    with tempfile.TemporaryFile() as errors, subprocess.Popen(
        [*command, binary, "--player"], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors,
        text=True,
    ) as child:
        metrics = []
        lists = []
        try:
            child.stdin.write(json.dumps(dict(id="demo-005", title="Synthetic performance", fixture=True)) + "\n")
            child.stdin.flush()
            for line in child.stdout:
                entry = line.split()
                if not entry:
                    continue
                match entry[0]:
                    case "LIST":
                        lists.append((entry[1], int(entry[2]) / 1e6))
                    case "DECODE_START":
                        decode_cpu, _ = process_stats(child.pid)
                    case "DECODE_END":
                        decode_end, _ = process_stats(child.pid)
                        print(f"decode: {int(entry[1]) / 1e6:.2f} ms wall, "
                              f"{int(entry[2]) / 1e6:.2f} ms worker CPU, "
                              f"{1000 * (decode_end - decode_cpu):.0f} ms process CPU", flush=True)
                    case "START":
                        start_cpu, _ = process_stats(child.pid)
                    case "END":
                        cpu, rss = process_stats(child.pid)
                        stamps = list(map(int, entry[3].split(",")))
                        elapsed = (stamps[-1] - stamps[0]) / 1e9
                        assert int(entry[2]) == ACTIVE, entry[:3]
                        intervals = [(right - left) / 1e6 for left, right in zip(stamps, stamps[1:])]
                        assert len(intervals) >= 30
                        metrics.append((entry[1], 100 * (cpu - start_cpu) / elapsed,
                                        1000 * (cpu - start_cpu) / len(intervals), median(intervals),
                                        quantiles(intervals, n=100, method="inclusive")[94], rss / 1024,
                                        int(entry[4]) / (1e6 * len(intervals))))
            assert child.wait(timeout=5) == 0
            assert [row[0] for row in metrics] == plan, metrics
            return metrics, lists
        except BaseException:
            child.kill()
            errors.seek(0)
            print(errors.read().decode(errors="replace"), end="")
            raise


def paired(binary, count, app_cpus, contrasts):
    series = {name: [] for name, _, _ in contrasts}
    layout = []
    for run in range(count):
        reverse = run % 2 == 1
        ordered = list(reversed(contrasts)) if reverse else contrasts
        plan = [mode for _, left, right in ordered for mode in ((right, left) if reverse else (left, right))]
        order = ("batch", "per-row") if reverse else ("per-row", "batch")
        with paced_alsa() as config:
            metrics, lists = trial(binary, plan, order, config, app_cpus)
        rows = iter(metrics)
        for name, _, _ in ordered:
            first, second = next(rows), next(rows)
            show_pair(run, name, first, second)
            before, after = (second, first) if reverse else (first, second)
            series[name].append(tuple(b - a for a, b in zip(before[1:], after[1:])))
        print(f"run {run + 1} layout ms/refresh: {lists}", flush=True)
        layout.append(dict(lists))
    for name, pairs in series.items():
        cpu, cpu_frame, _, p95, rss, thread_frame = map(median, zip(*pairs))
        print(f"{name}: median paired delta {cpu:+.2f} pp, {cpu_frame:+.3f} ms CPU/frame, "
              f"{thread_frame:+.3f} ms render thread/frame, p95 {p95:+.3f} ms, RSS {rss:+.2f} MiB")
    print("layout medians: per-row %.3f ms, batch %.3f ms" %
          tuple(median(sample[mode] for sample in layout) for mode in ("per-row", "batch")))


def show_pair(run, contrast, *rows):
    for name, cpu, cpu_per_frame, p50, p95, rss, thread in rows:
        print(f"{run + 1} {contrast} {name}: CPU {cpu:.2f}%, {cpu_per_frame:.3f} ms/frame, "
              f"UI {thread:.3f} ms/frame, interval p50 {p50:.3f} ms p95 {p95:.3f} ms, RSS {rss:.2f} MiB", flush=True)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--v", required=True, type=Path)
    parser.add_argument("--ui", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--font", required=True, type=Path)
    parser.add_argument("--pairs", default=4, type=int)
    parser.add_argument("--app-cpus", help="Optional taskset CPU list for the player process")
    parser.add_argument("--existing", action="store_true", help="Reuse an instrumented binary in the output directory")
    parser.add_argument("--overlay-only", action="store_true", help="Run only the paired comparison for total overlay cost")
    args = parser.parse_args()
    if args.pairs < 3:
        parser.error("Use at least three order-controlled pairs")
    args.output = args.output.resolve()
    args.output.mkdir(parents=True, exist_ok=True)
    os.environ["NICONICO_UI_FONT"] = str(args.font.resolve())
    binary = args.output / "probe" if args.existing else build(args)
    paired(binary, args.pairs, args.app_cpus, (OVERLAY,) if args.overlay_only else CONTRASTS)


if __name__ == "__main__":
    main()
