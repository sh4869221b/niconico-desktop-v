# Strict AVC and short-GOP playback integration

This branch starts at the short-GOP player `38cd917e1d515c92819e542c8b59935e8b2c8ffc`
and applies the strict AVC app changes from `efac7195f30819ef0f88a7d14e4a414f6f0103b9`
in their existing order. The 4-picture fragment, 12-picture queue, and 256 KiB
HTTP body limits stay at the values in the short-GOP player. The eight-picture
strict sample uses the existing offline `--fixture` entry. The loopback
player continues to use independent 4-picture fragments and its existing
generation, seek, preroll and retry rules.

## AAC change

An initial run of each unoptimized binary preserved all pictures and PCM.
In the baseline 30 fps run, median HTTP, AVC, AAC and worker-to-UI-accept
times were 1.00, 38.54, 90.62 and 8.72 ms per fragment. On the strict-only
build the corresponding medians were 1.06, 41.53, 94.44 and 6.07 ms. AVC
and AAC overlap in wall time. The combined decode interval followed AAC
in both runs.

The combined player caches only the cosine rows for the first 64 bins of the
long window and all 128 bins of the short window. The two immutable tables
hold 1.25 MiB per process and take 163,840 cosine calls at initialization.
They reuse the original floating-point expression and per-sample summation
order. Long-window bins 64 and above use the original formula. Direct
indexing avoids writes to V 0.5.2's array slice bookkeeping. Each AAC
decoder still owns its overlap, window and noise state. A seek or retry
continues to create a fresh decoder and consume the original preroll and
partial boundary access units.

Both short fixtures contain 225 unique AAC access units. The unchanged
fragment windows decode 269 units at 25 fps (29 preroll and 15 shared
boundary repetitions) and 287 at 30 fps (35 and 27). The 62 extra calls
are 21.6% of all 30 fps decode calls. This is a count of work performed
and does not predict a PCM-preserving speedup from state reuse.

## Matched Linux GUI runs

Each case used a fresh official UI process on the same Cloud host,
CPUs 0–3, a private Xvfb, llvmpipe with two threads, and paced virtual ALSA.
Both player binaries used V 0.5.2 (`7647ce1`), GCC 14.2.0, default GC, and
official `vlang/ui` at `2f6fd14e67cf3da8cae1dff162493b762ffc8289`. The
identical 4.8-second fixtures use 360p AVC and 48 kHz stereo AAC. A is
`38cd917e`, B is the integration with the AAC change. The three paired runs
used AB, BA and AB order. Run time starts before process launch and ends
at the final media stage, apart from CPU measurements that also include
post-EOF device drain. RSS is the player's sampled high-water mark. A/V is
the virtual sink's matched PCM cursor minus uploaded video PTS. Negative
values place the image ahead of the virtual sink. Physical audio and
display latency are outside this measurement.

| Pair | Build | fps | PTS/RGBA uploads | Audio gaps, ms | Player CPU, s | RSS, MiB | Max pictures / PCM frames | A/V p50 / p95, ms | First image, ms |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| AB1 | A | 25 | 120/120 | 0.0 | 7.68 | 238.0 | 12 / 17,920 | -21.3 / -7.3 | 641 |
| AB1 | A | 30 | 139/144 | 21.3 | 8.09 | 246.2 | 12 / 15,104 | -22.0 / -6.1 | 421 |
| AB1 | B | 25 | 119/120 | 0.0 | 6.79 | 252.8 | 12 / 19,968 | -21.6 / -7.1 | 379 |
| AB1 | B | 30 | 144/144 | 0.0 | 7.25 | 252.9 | 12 / 15,616 | -21.9 / -6.2 | 359 |
| BA2 | B | 25 | 120/120 | 0.0 | 6.58 | 252.6 | 12 / 19,456 | -21.2 / -9.2 | 330 |
| BA2 | B | 30 | 144/144 | 0.0 | 6.84 | 252.4 | 12 / 16,128 | -19.4 / -8.7 | 336 |
| BA2 | A | 25 | 120/120 | 0.0 | 7.19 | 238.4 | 12 / 18,944 | -21.9 / -9.8 | 353 |
| BA2 | A | 30 | 144/144 | 0.0 | 7.71 | 246.4 | 12 / 15,104 | -19.7 / -6.9 | 342 |
| AB3 | A | 25 | 120/120 | 0.0 | 7.10 | 238.2 | 12 / 18,944 | -21.3 / -8.6 | 371 |
| AB3 | A | 30 | 144/144 | 0.0 | 8.24 | 244.1 | 12 / 15,616 | -20.7 / -6.5 | 347 |
| AB3 | B | 25 | 120/120 | 0.0 | 6.66 | 252.6 | 12 / 19,968 | -21.0 / -8.2 | 440 |
| AB3 | B | 30 | 142/144 | 0.0 | 7.70 | 248.3 | 12 / 16,128 | -20.3 / -7.0 | 383 |

Every run delivered exactly 230,400 stereo frames from the continuous V
oracle. The independent FFmpeg signed 16-bit references differed by at most
1 LSB. Every uploaded image matched its independent PTS and RGBA hash.
The table counts uploads, including any missing display interval. The
largest short-fixture HTTP body was 42,826 bytes.

Median of the three per-run p50 / p95 values, in milliseconds:

| Build | fps | HTTP fetch | AVC | AAC | Joined decode | Worker done to UI accept |
|---|---:|---:|---:|---:|---:|---:|
| A | 25 | 1.12 / 2.77 | 44.14 / 60.50 | 108.21 / 127.58 | 108.34 / 127.70 | 7.28 / 16.01 |
| A | 30 | 1.09 / 2.80 | 43.22 / 63.46 | 96.26 / 120.00 | 96.42 / 120.15 | 8.11 / 16.58 |
| B | 25 | 1.07 / 3.70 | 43.91 / 59.80 | 86.78 / 103.09 | 87.01 / 103.48 | 6.71 / 15.13 |
| B | 30 | 1.07 / 4.30 | 40.53 / 51.12 | 77.64 / 105.15 | 77.76 / 105.41 | 7.00 / 16.01 |

Normal-run audio gap entry phases, in milliseconds:

| Pair | Build | fps | Entry phase and episode duration |
|---|---|---:|---|
| AB1 | A | 30 | awaiting ui accept 21.3 |

### HTTP delay control

The loopback server adds 550 ms to the response for fragment 9. Entry
phases below group silence by where each starvation episode began.

| Build | fps | PTS/RGBA uploads | Audio gaps, ms | Episode entry phases, ms |
|---|---:|---:|---:|---|
| A | 25 | 120/120 | 362.7 | injected delay fetch 362.7 |
| A | 30 | 144/144 | 384.0 | injected delay fetch 384.0 |
| B | 25 | 120/120 | 320.0 | injected delay fetch 320.0 |
| B | 30 | 144/144 | 384.0 | injected delay fetch 384.0 |

### Remaining deadlines

Median AAC stage time fell about 20% at each rate. The whole-player CPU
median went from 7.19 to 6.66 s at 25 fps and from 8.09 to 7.25 s at 30 fps.
Median RSS rose from 238.2 to 252.6 MiB at 25 fps and from 246.2 to 252.4 MiB at
30 fps. RSS includes the codec heap and graphics driver as well as the
1.25 MiB table. There were no cgroup CPU throttling periods during these
measurements.

The combined player omitted frame 7 in one 25 fps run and frames 66 and
82 in one 30 fps run. Those windows included UI tick gaps of 67.3 and
62.5 ms respectively. The PCM remained continuous in both cases. The
normal baseline's one 21.3 ms audio gap began with the worker ready and
the result awaiting UI acceptance. With the injected delay, the first
miss at either rate began while HTTP was held. Diagnose UI scheduling and
texture submission separately from AAC, especially on the observed late
render ticks. A 550 ms response stall still consumes the available
short-GOP audio headroom at the fixed queue cap. These short trials leave
normal-cadence reliability unresolved.

## Reproduce

Use the same host, available affinity and [pinned toolchain](incremental-loopback.md).
Prepare the legacy fixture and a continuous pure V PCM oracle using the
[32-second procedure](incremental-loopback.md#reproduce-on-linux). Build both
revisions with the same flags. The final define makes the pinned V compiler
write each diagnostic line and its newline in one operation, avoiding
interleaved UI and worker records. It changes tracing only for these builds.

```sh
vpath="$PWD/modules|@vlib|@vmodules"
v -prod -cc gcc -cflags '-fno-lto' -d demo_audio -d stream_trace -d stream_perf \
  -d builtin_writeln_should_write_at_once -path "$vpath" -o /tmp/matched-player cmd/niconico-desktop-v
python3 -B tests/incremental/short_cadence.py /tmp/matched-gops \
  --continuous-pcm /path/to/legacy/expected.pcm
taskset -c 0-3 python3 -B tests/incremental/cadence_window.py \
  --player /tmp/matched-player --font /path/to/japanese-font.otf \
  --fixture /tmp/matched-gops --output /tmp/one-matched-run
```

Repeat for both binaries in AB, BA and AB order with a fresh output directory
each time. The report contains timing by page, the RGBA hashes and exact PTS
of uploaded images, skipped images, virtual sink alignment, audio gaps,
per-process CPU, RSS and queue occupancy. Add `--delay-segment 9
--delay-seconds .55` for the controlled HTTP case. Use `--require-realtime`
when deadline misses should fail the run. The 8-image strict GUI fixture
is described in [the decoder integration notes](resumed-decoder.md).
