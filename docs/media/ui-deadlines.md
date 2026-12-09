# Normal-cadence UI deadlines

The comparison starts at `d6e91ef517be748abb18eb4869c8fb90a3e47b22`.
The [integration measurement](combined-playback.md) found three omitted
uploads after 62–67 ms UI callback gaps even though the virtual sink
delivered every source PCM sample with zero inserted silence.

The pinned official UI draws widgets before the player's `on_draw`, and
draws upper layers and ends its drawing work after that callback returns.
The current player uses continuous redraw. The pinned `Label.set_text`
assigns a string and has no invalidate side effect. The investigation
therefore leaves the display schedule and controls' contents in place.

## Measurement boundaries

A profiling-only wrapper around the original official UI frame callback
takes monotonic timestamps after gg pacing and before it returns to Sokol.
It also samples Linux main-thread CPU time. The original window owns the
callbacks, the context and the rendering. The wrapper keeps a fixed
4,096-record buffer and prints it after the window closes. A short run
with missing records is incomplete.

The inner marks distinguish mailbox poll, acceptance and PCM publication,
frame choice at the committed audio cursor, YUV to RGBA, the texture
transfer call, the image hash and related logging, and the textured-quad
submission. The outer callback measures official widget work around the
application. Time between outer callbacks can include pacing, event
handling, native swap and descheduling. It has no independent physical
scan-out timestamp. Texture transfer and draw submission are CPU-side
marks. The paced virtual ALSA cursor advances in 1,024-frame periods, and
its matched PCM timing is a proxy for A/V order. Physical audio and
display latency require their own measurements.

Each opening uses the same independent video PTS and RGBA oracle and the
continuous V PCM oracle. The baseline and candidate can be selected in the
same profiled binary. The candidate shares each chroma contribution across
the four luma samples in a 2×2 group without changing the BT.601 integer
result. A scalar comparison tests the full frame with varying chroma and
a preserved alpha sentinel. The candidate is available only in the profiling
build. Production retains the scalar conversion. Both profiles use the
same codec state, media clock, 4-picture fragment, 12-picture queue and
256 KiB transport bound.

## Controls

The normal and 65 ms UI-hold conditions run in alternating order. The
controlled hold occurs once before official widget drawing, after the
media cursor passes 1.2 s. Playback is still driven by the same audio
cursor. This identifies whether the trace can locate a known UI delay.
The HTTP condition uses the existing 550 ms delay for fragment 9. A
separate quiet diagnostic leaves upload and hashes active and suppresses
the textured-quad submission. Its images are excluded from playback
acceptance. The trace-off diagnostic keeps real drawing and the old
per-frame SHA path, and disables just the new callback trace. Every
comparison records the SHA/logging span separately from conversion and
texture transfer.

## Linux results

The matched run used V 0.5.2 (`7647ce1`), official UI
`2f6fd14e67cf3da8cae1dff162493b762ffc8289`, GCC 14.2, CPUs 0–3,
private Xvfb instances, two llvmpipe threads and the same paced 48 kHz
ALSA sink. Each rate and condition used three pairs, 24 trials in all.
Each trial played 4.8 seconds. A denotes scalar conversion and B denotes
cached chroma. All 24 delivered all 230,400 source stereo PCM frames
and every submitted image matched both the expected PTS and its RGBA
hash. For each omitted image, the report retains the callback and cursor
window that advanced beyond it.

Timing entries below are medians of per-run p95 values in milliseconds.
Omissions are totals across the three runs on each side.

| Condition | YUV→RGBA A/B | Outer callback A/B | Callback starts A/B | Omitted images A/B |
| --- | ---: | ---: | ---: | ---: |
| Normal 25 fps | 6.00 / 1.87 | 15.29 / 11.10 | 22.97 / 20.60 | 1 / 1 |
| Normal 30 fps | 6.55 / 2.46 | 16.23 / 12.10 | 24.71 / 21.91 | 5 / 8 |
| 65 ms hold 25 fps | 7.28 / 2.27 | 15.38 / 10.59 | 24.95 / 19.34 | 6 / 4 |
| 65 ms hold 30 fps | 5.97 / 2.09 | 16.32 / 11.27 | 24.61 / 19.76 | 9 / 7 |

| Condition | Inserted silence A / B, per run (ms) | Median CPU A/B (s) | Peak RSS A/B (MiB) | Peak video / staged PCM across both |
| --- | --- | ---: | ---: | ---: |
| Normal 25 fps | 0, 0, 0 / 512.0, 0, 0 | 9.01 / 8.64 | 253.1 / 252.7 | 12 / 18,944 |
| Normal 30 fps | 2069.3, 0, 0 / 1749.3, 0, 0 | 9.91 / 10.36 | 252.8 / 252.7 | 12 / 15,104 |
| 65 ms hold 25 fps | 789.3, 0, 1664.0 / 0, 0, 0 | 10.83 / 8.56 | 252.6 / 252.8 | 12 / 18,944 |
| 65 ms hold 30 fps | 0, 0, 1557.3 / 0, 0, 1706.7 | 9.78 / 9.22 | 253.3 / 252.9 | 12 / 15,104 |

There was no cgroup CPU throttling during the matched runs. CPU time
includes all player threads. Staged audio is reported in stereo PCM frames.
The normal-trial median virtual cursor minus image PTS was −20.97/−23.65 ms
at 25 fps and −19.25/−22.55 ms at 30 fps. All uploaded frames met the old
callback-cursor deadline check and were less than a frame late under the
virtual sink check. These statistics apply only to uploaded frames, so the
omissions still count. Gap onset for the normal and held trials was
classified as decode in 83 cases and ready-waiting-for-UI in six. The
early pair's stalling on both sides at 30 fps and its disappearance on
later pairs show why the first run is insufficient for a speed claim.

The candidate shortened conversion p95 in every matched pair. On normal
runs, texture transfer p95 was 0.30–0.44 ms, acceptance work 0.09–0.15 ms,
worker-ready to accept 15.5–16.7 ms and the existing SHA/log span
8.3–10.0 ms. The time between callbacks had a p95 of about 16.1 ms.
Quad submission was below 0.01 ms at p95 of the CPU-side mark.

In one candidate 30 fps trial four consecutive omissions occurred over a
158.2 ms callback-start gap after the relevant pages had been accepted.
157.3 ms fell between callback invocations, following a 0.95 ms callback.
A separate 25 fps omission followed a 61.4 ms callback with 18.2 ms
inside the player and 43.2 ms around it in the official UI frame. That
player interval included 5.9 ms of conversion and 7.6 ms of SHA/logging.
Another affected startup exposed a 134.8 ms first-media callback, including
about 68.7 ms of sink and worker acceptance work. These cases have
different timing profiles. The trace cannot attribute the gap between
callbacks to a specific native event, swap operation, or scheduler delay.

The known hold measured about 65.1 ms in every held run. With the HTTP
delay all four runs still uploaded every expected image. Inserted silence
was 341.3 ms on both sides at 25 fps and 384.0/405.3 ms at 30 fps.
The initial gap tracked the injected HTTP delay and the complete source
PCM arrived afterward. With the new callback trace disabled, one 30 fps
pair uploaded all 144 images on each side, while the old UI counters
still measured 102.6/116.4 ms maximum start gaps. This is a small check
on added trace overhead. It leaves the old SHA trace enabled and does
not bound the overhead of that path. The no-quad check still had long
callback gaps and produced 144/141 verified uploads. Suppressing drawing
cannot be treated as a presentation result.

No measured reduction in normal omissions transferred from the conversion
benchmark, so the production build keeps the existing conversion. The
profiles also leave presentation timestamps, queue limits and buffering
decisions as in the integration base.

## Reproduce and regression checks

Prepare the legacy fixture and continuous PCM using the
[32-second procedure](incremental-loopback.md#reproduce-on-linux).
Use a Japanese font available to the test, and fresh output directories.
FFmpeg is used to build and verify the fixtures, outside the player.

```sh
vpath="$PWD/modules|@vlib|@vmodules"
v -prod -cc gcc -cflags '-fno-lto' -d demo_audio -d stream_trace -d stream_perf \
  -d stream_ui_deadline -d builtin_writeln_should_write_at_once \
  -path "$vpath" -o /tmp/deadline-player cmd/niconico-desktop-v

legacy=/path/to/legacy-fixture
font=/path/to/japanese-font.otf
python3 -B tests/incremental/short_cadence.py /tmp/deadline-gops \
  --continuous-pcm "$legacy/expected.pcm"
python3 -B tests/incremental/ui_deadlines.py --player /tmp/deadline-player \
  --font "$font" --fixture /tmp/deadline-gops --output /tmp/deadline-matched
```

For one pair for both rates with the HTTP delay, add `--pairs 1 --condition
http`. For a trace-off pair at 30 fps, add `--pairs 1 --rate 30
--condition normal --trace-off`. Use `--pairs 1 --rate 30 --condition
quiet` for the no-quad check. Use a distinct output directory for each.
The harness writes the inputs' hashes, per-run callbacks, per-omission
windows, exact PCM and video checks, and a paired summary.

```sh
export NICO_UI_DEADLINE_BASELINE=1 NICO_UI_DEADLINE_TRACE=0
python3 -B tests/incremental/benchmark.py --diagnostic --cpus 0-3 \
  --baseline /tmp/deadline-player --font "$font" --fixture "$legacy" \
  --oracle "$legacy/expected.pcm" --output /tmp/deadline-legacy
taskset -c 0-3 python3 -B tests/incremental/smoke.py --case interactions --case retry \
  --player /tmp/deadline-player --font "$font" --fixture "$legacy" \
  --oracle "$legacy/expected.pcm" --output /tmp/deadline-interactions
v -cc gcc -d demo_audio -path "$vpath" cmd/niconico-desktop-v/stream_decode_test.v
v -cc gcc -d demo_audio -d demo_earlier_b -path "$vpath" cmd/niconico-desktop-v/player_test.v
```

The 32-second run uploaded all 80 expected PTS/RGBA frames and captured
all 1,536,000 source PCM frames with zero inserted periods. It peaked at
260.9 MiB and 12 queued pictures, with a maximum 189,440 staged stereo
frames on the legacy schedule. The interaction test passed delayed
boundary, pause/resume, stale-fetch rejection and paused reference-B seek.
A truncated segment was rejected, and the GUI retry recovered. In the
separate built-in eight-picture fixture, opening the 48 kHz entry in the
catalog and seeking to approximately 47 ms yielded the expected early B
frame. A Linux window crop matched 99.84% of the oracle's RGB pixels
against 86.85% and 87.00% for its adjacent pictures. The native fixture
build uses the same flags as its test, with `-o /tmp/earlier-b-player
cmd/niconico-desktop-v` and is opened with `--fixture`.
