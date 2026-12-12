# Profiling the 32-second loopback stream

The playback baseline is `aa31b346535d0f64f1f1a0179cee7bccc86df600`.
Its stress logs showed segments that buffered after the server had sent the
entire response in about 1 ms. That evidence establishes that the local HTTP
server was already done at those boundaries. It leaves worker computation,
thread scheduling, UI acceptance, and the audio sink as possible causes.

The application profiler timestamps media GETs, fMP4 demux, AVC, RGBA conversion,
AAC, and result acceptance. Decode timing includes Linux worker CPU time and a
sample of V GC counters. UI measurements include the upload call and callback
duration. The interval between UI callbacks also includes layout, graphics and
scheduling outside the callback. The hardware driver or compositor timings
require separate measurement. The profiler hashes the exact RGBA submitted for
upload, so the Linux harness can compare all 80 frames to offline reference
hashes. Both binaries incur this diagnostic overhead.

The virtual ALSA output is compared block by block with the continuous pure V
PCM oracle. A missing source block fails the test. A block of added silence
counts as a missed PCM deadline and is assigned to the fetch/decode/accept
phase at the preceding backend write completion. This timestamp is a proxy for
the time the callback requested more PCM. Backend write interval variation is
reported separately from missing media at the callback.

The candidate replaces the per-draw channel `select` with a nonblocking
`try_pop` when a worker is in flight. The pinned V implementation's generic
`select` allocates subscription structures and sets up a semaphore. A
single-thread empty-mailbox microbenchmark with 200,000 polls per run gave
about 29–32 ms and 35.2 MB of cumulative GC allocation for `select`, and
3.2–3.7 ms and zero measurable allocation for `try_pop`. At the player's
actual draw count, that isolated difference is small. The playback A/B
measures whether it changes deadlines, peak RSS, or CPU at all.

Both variants retain the same single media worker, three decoded GOP slots,
230,400-frame PCM ring, initial playback start, timeouts, lifetime rules and
audio device. There is no decoder or fixture change. The harness runs serial
A/B pairs with reversed order, using the same CPU affinity, compiler, GC,
local fixture, Xvfb with two llvmpipe threads, font and paced virtual ALSA
configuration. It measures a separate pair with a fixed one-second delay to
the GET for segment 1. It records file and binary hashes, CPU quota and
throttling counters, per-segment timings and RSS, exact output, and paired
deltas. A pinned affinity does not control other host workloads.

## Run the comparison

Generate the fixture and `expected.pcm` using the
[loopback playback procedure](incremental-loopback.md). Use the same V 0.5.2
and official UI pins. In two disposable copies of the archived profiling tree at
`e88c8513844fb710a7d8076a5f29ed0be3cbfa67`, apply
`tests/incremental/mailbox-candidate.patch` only to the candidate. Build each
using identical flags.

```sh
v -prod -cc gcc -d demo_audio -d stream_trace -d stream_perf \
  -path "$PWD/modules|@vlib|@vmodules" -o /path/to/player cmd/niconico-desktop-v
python3 -B tests/incremental/benchmark.py \
  --baseline /path/to/baseline --candidate /path/to/candidate \
  --fixture /path/to/generated --oracle /path/to/generated/expected.pcm \
  --font /path/to/japanese-font.otf --output /path/to/new-results \
  --cpus 0-3 --pairs 3
```

Choose a CPU range available on the test host. Run without other local builds.
The `--diagnostic` option runs a single baseline. The profile flag can be
combined with the pre-existing `stream_trace` flag for the Linux measurement.
