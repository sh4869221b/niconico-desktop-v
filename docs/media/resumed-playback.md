# Incremental playback verification

The starting point was the archived profiling work at
`e88c8513844fb710a7d8076a5f29ed0be3cbfa67`. The archived mailbox patch was
available and unapplied. The previous three normal pairs recorded 0, 198 and
127 inserted ALSA periods before the mailbox change and zero in its three
candidate runs. With one delayed request, the candidate inserted 144 periods
and the baseline inserted 64. Peak RSS did not improve consistently. The
mailbox patch stays experimental.

The 32-second fixture was regenerated with the existing offline generator.
The playlist, initialization segment and all 20 fragments matched the
archived bytes. The initial Linux reproduction through `--loopback-player`
matched all 80 uploaded RGBA hashes and all 1,536,000 stereo PCM frames.
There were zero inserted periods, decode p95 was 1,353 ms per 1,600 ms
segment and peak RSS was 268,412 KiB. Prior stalls occurred while AAC-heavy
segments were still being decoded after their HTTP responses had completed.

## Queued picture storage

The worker now publishes the immutable decoded YUV planes in PTS order. The UI
converts the selected frame into one reusable RGBA upload buffer. The texture
upload consumes the source pixels during the call in the pinned Sokol
implementations. The buffer stays on the UI thread across seeks. Every
upload rewrites its RGB values, and alpha is initialized once to 255. The
same BT.601 conversion is used by the existing static demo.

With 12 scheduled 640×360 pictures, the video payload bound including the
scratch is 5,068,800 bytes, down from 11,059,200 bytes. The slot count, PCM
ring, initial start, HTTP budgets and decoder implementation are unchanged.
The fixed-size result mailbox can retain a previous result until its next
write. The process RSS also includes codec scratch, GC, fonts and the
software graphics driver.

The profiling build reports UI conversion separately from the upload and the
worker. It logs the SHA-256 of each submitted RGBA image. The comparison uses
the archived baseline and the new implementation with the same V 0.5.2
`7647ce1` and vlang/ui `2f6fd14e67cf3da8cae1dff162493b762ffc8289`.
See [the benchmark procedure](incremental-profile.md) for the command and
virtual ALSA setup. Build the resumed branch as the candidate without
applying the mailbox patch.

## Linux player comparison

Three normal pairs ran in AB, BA and AB order, followed by one delayed pair.
All runs fixed affinity to CPUs 0–3 and used the byte-identical fixture, the
same Xvfb, two llvmpipe threads, and the same paced 48 kHz virtual ALSA sink.
The cgroup reported no CPU throttling during the eight runs. Each run matched
all 80 RGBA images and all 1,536,000 stereo PCM frames against its oracle.

| Metric | Archived RGBA queue | YUV queue and single RGBA scratch |
| --- | ---: | ---: |
| Peak RSS by normal pair, KiB | 268,792 / 268,520 / 268,380 | 260,072 / 260,660 / 260,400 |
| Median peak RSS, MiB | 262.2 | 254.3 |
| Median GC allocated bytes between first and last completed decode | 285,604,512 | 216,413,232 |
| Peak sampled GC heap, MiB | 168.1 | 160.1 |
| Normal inserted audio periods | 0 / 0 / 0 | 0 / 0 / 0 |
| Inserted periods with 1 s extra response delay on segment 1 | 19 | 20 |

Peak RSS fell by 7.7–8.5 MiB in each normal pair. Median first-image latency
was 1.105 s and 1.086 s, respectively. The UI converted each displayed frame
in 3.1–3.6 ms at the trial medians and 5.6–6.1 ms at p95. One conversion span
reached 94.6 ms. Every picture was presented within its 400 ms target
interval in this slow-cadence fixture. These observations do not establish
a UI budget at 25 or 30 fps.

The delayed response arrived in about 1,002 ms for both builds. Both
underruns occurred at segment 1 while it was decoding, after the deliberate
network delay had consumed the available headroom. All source audio still
arrived in order. The candidate reduces memory. A speedup or underrun
improvement was not shown.

The Linux official-UI smoke test also passed pause and resume, same-generation
recovery after a delayed fragment, stale-generation rejection, reference-B
seek and retry after a truncated response. The paused seek screenshot matched
99.84% of the offline reference pixels in the comparison rectangle. The
profiling guard was corrected so builds without `-d stream_perf` compile.

## 25 and 30 fps decode-only probes

Each test packages two 1.6-second pages using the same original four AVC
access units, repeated as closed IDR/P/reference-B/B GOPs. PTS orders the
pictures as IDR/reference-B/B/P. FFprobe checks the original packet bytes,
decode/presentation timestamps and keyframe flags. FFmpeg generates the
independent YUV and PCM references offline. The app retains its pure V
decoders.

| Rate | Pictures checked | Fragment bytes | Demux + AVC + AAC per page | Peak probe RSS |
| --- | ---: | ---: | ---: | ---: |
| 25 fps | 80 | 420,254 / 421,538 | 1.860 / 1.698 s | 15,336 KiB |
| 30 fps | 96 | 499,244 / 500,528 | 1.815 / 1.992 s | 15,452 KiB |

Every YUV picture and PTS matched the independent display-order reference.
Each fixture produced all 153,600 stereo PCM frames. The per-page V decoder
matched the continuous V decoder bit for bit, and differed from the FFmpeg
signed 16-bit PCM by at most 1 LSB. The timings are from a single Linux run
per rate on CPU 4 under the pinned V compiler and default GC. They exclude
oracle comparisons, RGBA conversion, the GUI and the audio sink. All four
pages took longer to decode serially than their 1.600-second duration.

Through the actual `--loopback-player` entry point, both fixtures were
rejected by the loopback profile's video-timescale check before a video
fragment was requested. The 40/48 pictures per fragment and the fragment
bytes also exceed the four-picture and 256 KiB limits independently of
that first rejection. The probe validates correctness in the supported
decoder subset. It does not establish real-time playback at either rate.

```sh
python3 -B tests/incremental/cadence.py /tmp/cadence
v -prod -cc gcc -path "$PWD/modules|@vlib|@vmodules" \
  -o /tmp/cadence/probe tests/incremental/cadence_probe
taskset -c 4 /tmp/cadence/probe /tmp/cadence/25
taskset -c 4 /tmp/cadence/probe /tmp/cadence/30
```

Use an available CPU ID on another Linux host. FFmpeg 7.1.5 was used for the
offline references. The measured player does not load FFmpeg.
