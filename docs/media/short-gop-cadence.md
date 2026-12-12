# Short closed-GOP loopback playback

The playback baseline is `bdb04b778eab7e31dc5b03f286428120f43bba9a`.
The baseline executable was tested through `--loopback-player` against
three distinct limits.

| Input | First rejection |
| --- | --- |
| Previous 25/30 fps fixtures, 40/48 pictures per 1.6 s | Initialization timescale, before any media request |
| Same fragments with the legacy initialization timescale | HTTP Content-Length, above the 256 KiB budget |
| Legacy initialization and a 104,294-byte fragment with 8 pictures | Fragment sample count |

The added synthetic profiles contain one four-picture closed GOP per
fragment. At 25 fps a fragment is 160 ms. At 30 fps it is exactly four
ticks at 30 Hz, with `0.133333` in the playlist. Absolute boundaries are
converted independently on the 48 kHz clock. For example, 133,333,333 ns
is audio frame 6400, the start of the second 30 fps fragment.

| Profile | Duration | Fragments | Pictures | Fragment size |
| --- | ---: | ---: | ---: | ---: |
| 25 fps | 4.8 s | 30 | 120 | 42,049–42,826 bytes |
| 30 fps | 4.8 s | 36 | 144 | 41,758–42,513 bytes |

The playlist and HTTP limits stay at 40 fragments and 256 KiB per
fragment. The player still holds at most three scheduled GOPs, or 12 YUV
pictures, plus the existing RGBA upload scratch. One job owns one fetched
body and one reserved GOP slot. The paired track decoders each read the
same immutable demuxed samples. Both complete before the job publishes a
single result. The seek generation still cancels both tracks at sample
boundaries. Their wall-clock timing spans can overlap. Reported worker CPU
time includes both threads when they decode in parallel.

A 25 fps fragment carries 7680 stereo frames and a 30 fps fragment carries
6400. Fragment boundaries need not coincide with AAC access-unit boundaries.
The fixture includes the AUs that intersect its audio window and, where
available, one more AU for AAC preroll. The player decodes with that coverage
and queues just the exact intersecting samples. The first and last
fractions of a shared AU therefore contribute once each. This format assumes
the explicitly generated AAC without PNS. It is a loopback fixture profile,
and the existing 1.6-second profile remains available.

## Independent references

The generator preserves all bytes of the original four AVC access units.
FFprobe checks absolute DTS, presentation offsets and sync flags. The
decode order is IDR/P/reference-B/B. Presentation order is IDR/reference-B/B/P.
FFmpeg verifies YUV, and an independent BT.601 conversion provides the
expected RGBA hashes for the UI uploads. Independent FFmpeg decoding of
each fragment followed by trimming matched continuous FFmpeg PCM exactly.
The continuous V oracle agrees with FFmpeg to at most one signed 16-bit
sample value on either channel over 230,400 stereo frames. Files generated
for testing are kept outside the repository.

The profiling build can use the same executable and fixtures for serial or
overlapped-track measurements. Set `NICO_STREAM_COMPARE_SERIAL=1` for the
serial comparison on short GOPs. Keep affinity, rendering, virtual sink and
compiler flags fixed. Audio deadlines count zeroed virtual output periods.
Video counts record uploaded source ordinals and the selected media cursor.
Comparison to the time of virtual ALSA writes is a timing proxy for the test
sink; physical output latency requires a separate measurement.

## Controlled track scheduling comparison

Using the same V 0.5.2 `7647ce1` profiling executable, official vlang/ui
`2f6fd14e67cf3da8cae1dff162493b762ffc8289`, Xvfb and virtual 48 kHz ALSA,
three normal pairs at each rate ran in reversed order on CPUs 0–3. The first
runs showed that serial decode consistently consumed more than a fragment's
time. The median track times are wall times and overlap in the paired case.

| Rate and scheduling | HTTP | Demux | AVC | AAC | Whole decode stage | GET to UI acceptance |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 25 fps serial | 1.51 ms | 0.06 ms | 50.01 ms | 124.85 ms | 177.79 ms | 185.45 ms |
| 25 fps parallel | 1.50 ms | 0.07 ms | 57.71 ms | 135.94 ms | 136.12 ms | 150.66 ms |
| 30 fps serial | 1.49 ms | 0.06 ms | 49.07 ms | 104.70 ms | 154.25 ms | 167.41 ms |
| 30 fps parallel | 1.47 ms | 0.07 ms | 60.08 ms | 121.10 ms | 121.21 ms | 134.03 ms |

Video conversion on the UI thread had a median of 3.49 ms and median
texture uploads were 0.13–0.14 ms in the parallel measurements. Added audio
silence at 25 fps fell from 661–875 ms per normal serial run to 0–64 ms.
At 30 fps it fell from 1024–1515 ms to 0–21.3 ms in the three comparison
pairs. A separate normal diagnostic run at 30 fps buffered for 640 ms.
All source audio and uploaded pixel hashes matched in the comparison.
The parallel 30 fps case displayed all 144 pictures in one run and skipped
two in each of two other normal runs. At 25 fps it displayed all 120 in
each of the three comparison runs. Median A/V cursor offset in the virtual
sink was about 20 ms with video ahead. Peak player RSS was 246.1 MiB and
the observed maxima were 12 pictures and 17,408 queued stereo frames.

A 550 ms delay on fragment 9 produced one episode of buffering at both
rates, beginning during the injected HTTP delay. Added silence was 384.0
ms at 25 fps and 469.3 ms at 30 fps. Both then produced every source sample
and picture. The normal runs show a reduction in underruns, with residual
decode and UI deadline misses under variable Cloud load.

The comparison exposed a case where a first upload of a GOP's last
picture could occur exactly as its display interval expired during a
stall. The renderer now uses the same cursor for page promotion and
frame selection. It keeps the previously submitted texture during
buffering and skips a new upload for an expired interval.

## Final guarded player

The final build was tested twice in the normal parallel condition, once
serially and once with the 550 ms response delay at each rate. Every run
matched all 230,400 stereo PCM frames and every uploaded image matched its
independent PTS and RGBA oracle. There were zero first uploads after an
image's media interval expired.

| Condition | 25 fps pictures / inserted silence | 30 fps pictures / inserted silence |
| --- | ---: | ---: |
| Parallel normal 1 | 120/120 / 0 ms | 140/144 / 533.3 ms |
| Parallel normal 2 | 119/120 / 213.3 ms | 144/144 / 42.7 ms |
| Serial normal | 120/120 / 789.3 ms | 144/144 / 1,429.3 ms |
| Parallel, fragment 9 response delayed 550 ms | 120/120 / 405.3 ms | 143/144 / 661.3 ms |

In the delayed runs, the first underrun started during the injected HTTP
wait. Other underruns occurred during decode or while awaiting UI acceptance.
The normal 30 fps misses occurred mostly with decode still running, and the
virtual sink emitted all original PCM in order when the data arrived. Peak
RSS was 245.9 MiB, with at most 12 pictures and 17,920 queued PCM frames.
These short trials do not establish sustained gapless playback at 30 fps.

A paused 30 fps GUI seek to 1.890 seconds selected the expected picture and
started a new generation. The seek landed at PCM frame 90,720, inside an
AAC access unit. Resuming produced all 139,680 remaining source stereo
frames exactly, with three added silent periods. The virtual file sink
opens a new capture on seek, so its final file was checked against the
matching suffix of the interposer's whole-process trace.

## Legacy 32-second regression

Regenerating the legacy fixture produced the same initialization segment,
playlist and 20 media fragments byte for byte. The current player matched
80/80 presented RGBA hashes and all 1,536,000 stereo PCM frames on a
no-delay replay, with zero inserted silent periods and decode p95
1,296.5 ms. Pause/resume, delayed-boundary recovery, stale generation,
B-frame seek and the retry after truncation were checked through the window.

An earlier run of the legacy smoke test also recovered every source
frame and sample. It inserted 46 silent periods at 28.8 seconds when
fragment 18's AAC decode took 4.23 seconds after a sub-millisecond
HTTP response. This precedes the smoke test's final-fragment gate.
The no-delay replay shows the legacy playback can still complete cleanly,
and the earlier run shows it retains buffering under slow decode.

## Reproduce

Generate the existing 32-second fixture and its continuous V
`expected.pcm` using the [legacy procedure](incremental-loopback.md).
Then generate the smaller closed-GOP fragments and build the same official
UI profiling executable as used for the measured player.

```sh
python3 -B tests/incremental/short_cadence.py /tmp/short-gops \
  --continuous-pcm /path/to/legacy/expected.pcm
v -prod -cc gcc -d demo_audio -d stream_trace -d stream_perf \
  -path "$PWD/modules|@vlib|@vmodules" -o /tmp/cadence-player cmd/niconico-desktop-v
taskset -c 0-3 python3 -B tests/incremental/cadence_window.py \
  --player /tmp/cadence-player --font /path/to/japanese-font.otf \
  --fixture /tmp/short-gops --output /tmp/parallel-results
```

Choose CPUs available on the host. The same command with `--serial` and
a fresh output directory records the serial case. Use
`--delay-segment 9 --delay-seconds .55` for the controlled HTTP delay,
or `--require-realtime` to fail the run on an audio stall, an omitted
picture or a detected video deadline miss. The default report records
deadline misses so the PCM and picture results remain available for
analysis. Use `--legacy-fixture` with the original executable and the
output of `cadence.py` to reproduce the three admission limits.
