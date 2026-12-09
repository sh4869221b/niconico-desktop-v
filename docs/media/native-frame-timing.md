# Linux native timing for loopback playback

This diagnostic starts from `25aa28b1f07d668097cf28b66d55116d967bcbc5`.
The [previous UI measurement](ui-deadlines.md) found one 158.2 ms
callback-start interval at 30 fps with 157.3 ms outside the official UI
callback. That particular sample cannot be attributed retrospectively.

## Observed boundaries

The tested V 0.5.2 executable uses the Sokol X11 loop with a direct EGL
swap call. The executable imports `eglSwapBuffers`, and the native
trace confirmed successful calls. This probe is for that path. The pinned
Sokol tree also contains an alternate GLX path with dynamically resolved
swap, which this probe does not cover.

The Linux test runner loads the timing probe only in the attached trials.
It records the main thread's direct executable calls to EGL swap, X11
window attributes, pending events and flush, the bounded X11 socket poll,
and sleeps such as gg pacing. Only a single X11 fd with a bounded
`POLLIN` request is counted as the Sokol poll. Library-internal calls and
other threads are excluded. Calls are recorded in an 8,192-row fixed
buffer and written after window close. The runner rejects overflow,
overlapping rows, failed swaps and insufficient coverage. The attached
normal runs each observed exactly one full swap per steady playback gap.

The application callback marks and native call marks share
`CLOCK_MONOTONIC`. Per-call thread CPU time is reported for complete calls
inside the interval. The remaining wall duration is reported as residual.
A large wall duration with little main-thread CPU locates where the
thread spent wall time. It cannot distinguish a blocked wait from
runnable time lost to scheduling, nor identify activity in Mesa, Xvfb
or a worker thread. A successful swap call or quad submission provides
no scanout or physical audio timestamp.

The phase boundaries are first X11 connection to first official UI
callback, subsequent callbacks through the first positive media cursor,
and playback after that callback through EOF. The first interval includes
both X11 connections, window and EGL setup, UI initialization and early gg
work. It is wider than the window creation call alone.

## Controlled comparison

We reused the pinned scalar profile executable from the previous
revision. There were no V, official UI or codec source changes in this
branch. The Linux 6.18.64 run used V 0.5.2 `7647ce1`, official UI
`2f6fd14e67cf3da8cae1dff162493b762ffc8289`, GCC 14.2.0, CPUs 0–3,
private Xvfb instances, two llvmpipe threads, and the same paced 48 kHz ALSA
sink and 4.8-second clear local fixtures. The runner records the hashes
of the fixture, font and executable. Cgroup throttling increments were
zero in all 15 runs. This is a cgroup observation, with other host
competition still possible.

Three normal pairs at each frame rate alternated detached/attached and
attached/detached. The outer UI trace and legacy per-image SHA and logging
were identical in both arms. The second control added a single 60 ms
sleep immediately before the 125th swap at 30 fps, with three runs.
The sleep had its own marks, and the real EGL call still ran as usual.

| Normal playback | Median of outside-gap p95 values, detached / attached (ms) | Longest outside gap, detached / attached (ms) | Image omissions total, detached / attached | Player CPU median, detached / attached (s) |
| --- | ---: | ---: | ---: | ---: |
| 25 fps | 16.093 / 16.123 | 114.8 / 118.9 | 2 / 1 | 9.37 / 9.26 |
| 30 fps | 16.102 / 16.088 | 85.9 / 27.3 | 2 / 4 | 9.78 / 9.13 |

The medians were close and individual tail gaps and omissions varied in
both directions. The comparison gives no repeatable direction of observer
effect. It does not establish a tight bound on its tail cost. The old
SHA/log path remained active to preserve the exact image oracle. Its
per-run p95 in the 12 normal trials ranged from 7.7 to 19.6 ms.
The comparison isolates the added native probe and does not estimate the
timing of untraced production playback.

All 15 runs delivered the full 230,400 source stereo PCM frames in order
and matched the PTS and RGBA oracle for every submitted frame. Inserted
silence was zero in the normal 25 fps runs. The last 30 fps normal pair
had 85.3 ms detached and 810.7 ms attached, with zero in its other normal
pairs. The hold trials measured 0, 192.0 and 21.3 ms of inserted silence.
The maximum staged PCM was 18,944 stereo frames, the maximum video
queue was 12 pictures and peak player RSS was 253.0 MiB across the 15
runs. Picture omissions are counted separately from PCM equality.

The three injected sleeps took 60.09–60.14 ms in steady playback, and
their enclosing outside gaps were 65.48–68.55 ms. Real swap in those same
gaps took 3.41–6.70 ms. The main thread used 0.25–0.27 ms of CPU over the
whole gap. A separate 145.24 ms swap occurred in the first hold trial,
outside the callback gap containing the injected delay.

## Natural long gaps

The first X11 connection to first callback took 234.9–367.4 ms in
attached normal runs. After that first callback, maximum outside waits
before the first positive media cursor were 15.9–17.5 ms. The three
attached omissions at startup followed 59.8–72.5 ms *inside* the
previous official callback and 8.4–13.9 ms outside it. They are counted
separately from steady playback.

In attached normal playback, per-run p95 values for observed calls
were 6.7–11.9 ms for EGL swap, 11.1–12.1 ms for poll, 1.8–4.7 ms for
X11 window attributes, and 3.4–5.5 ms for sleeps. Residual per-gap p95
was 0.04–0.06 ms.

Two natural 25 fps gaps exceeded 100 ms outside the callback under the
same conditions but in different calls:

| Pair | Callback-start interval (ms) | Outside callback (ms) | Dominant observed call | Call wall / UI CPU (ms) |
| --- | ---: | ---: | --- | ---: |
| 1 | 119.65 | 118.86 | X11 socket poll requested for 9 ms | 111.26 / 0.022 |
| 3 | 123.38 | 114.70 | EGL swap | 112.70 / 0.198 |

Those two specific gaps did not omit an upload. The two omissions in
steady attached 30 fps playback followed previous callback durations of
79.37 and 41.50 ms, and outside waits of 15.24 and 24.04 ms. The
attached runs therefore show real native stalls as well as separate
application/official UI callback stalls. They do not establish a common
cause for the earlier 30 fps loss or a reproducible product correction.
The prior RGBA experiment remains profiling-only.

## Reproduce

Use the [pinned toolchain and fixture procedure](ui-deadlines.md#reproduce-and-regression-checks)
to build the `stream_ui_deadline` profile and prepare the same
short-GOP PCM/RGBA fixtures. The test needs the Linux X11 and EGL
development headers, Xvfb, and CPUs 0–3 available to the process.
The native probe is built by the harness, loaded solely into the test
processes and omitted from the product executable.

```sh
python3 -B tests/incremental/native_frame_timing.py \
  --player /tmp/deadline-player --font /path/to/japanese-font.otf \
  --fixture /tmp/deadline-gops --output /tmp/native-frame-matched
```

For a smoke run, add `--pairs 1 --rate 30 --holds 1`. The harness
writes the attached native TSV streams, per-trial PTS/PCM reports,
per-gap timing and a combined summary in the fresh output directory.
The full comparison should be run without other local test jobs on the
same CPUs. Windows CI covers the pinned V player build and transport,
PCM and fixture tests. The timing probe specifically requires Linux
X11/EGL. Neither environment measures physical presentation.
