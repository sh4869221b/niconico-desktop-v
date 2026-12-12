# Incremental loopback HLS playback

The official UI player has a separate `--loopback-player PORT` mode for the generated clear stream. The port is numeric and the client addresses IPv4 loopback directly. Its finite index admits one initialization fragment and up to 40 independent video/audio fragments. The legacy layout uses four 640×360 AVC pictures and 75 stereo AAC-LC access units per 1.6 seconds at 48 kHz. Starting with segment 1, the fixture repeats the preceding audio access unit for seek preroll. The synthetic AAC source disables PNS. The [25/30 fps short-GOP profiles](short-gop-cadence.md) retain four pictures per fragment and trim overlapping AAC to the exact video duration.

One network and decode worker produces one result at a time. The UI owns the index, current presentation segment and two prefetch slots, and PCM producer. It starts a worker only when there is room for its result. The input caps are 8 KiB of response headers, 8 KiB for the playlist, 64 KiB for initialization, and 256 KiB per media fragment. Each segment starts a new strict AVC decoder at an IDR, decodes in DTS order, and sorts the four finished pictures by their absolute PTS. A fresh AAC decoder discards its preroll output. The index identifies the target GOP directly on seek.

The audio callback reads a fixed stereo PCM ring and publishes its consumed media frames. Pause and starvation freeze that media clock. Device underrun produces silence without consuming media samples. The UI may display a new frame up to one render tick after the audio cursor crosses its PTS. When output is unavailable, a bounded monotonic clock advances only to the end of decoded data. Seek and stop join the current audio sink and retire queued pictures. A generation token cancels the old worker and gates all results before they reach the UI. A new generation waits for the single worker slot, even when seeks arrive rapidly.

## Reproduce on Linux

Use V 0.5.2 (`7647ce1`), the official `vlang/ui` checkout at
`2f6fd14e67cf3da8cae1dff162493b762ffc8289`, GCC, the platform graphics and ALSA
headers, and a Japanese font. Set `VMODULES` to the folder containing the UI checkout.

```sh
vpath="$PWD/modules|@vlib|@vmodules"
out="$(mktemp -d)"
export NICO_STREAM_TESTDATA="$out/fixture"

python3 -B tests/incremental/fixture.py "$NICO_STREAM_TESTDATA"
v -cc gcc -d demo_audio -path "$vpath" cmd/niconico-desktop-v/stream_decode_test.v
v -cc gcc -d demo_audio -path "$vpath" cmd/niconico-desktop-v/stream_audio_test.v
v -prod -cc gcc -d demo_audio -d stream_trace -path "$vpath" \
  -o "$out/player" cmd/niconico-desktop-v
python3 -B tests/incremental/smoke.py --player "$out/player" --font /path/to/japanese-font.otf \
  --oracle "$NICO_STREAM_TESTDATA/expected.pcm" --fixture "$NICO_STREAM_TESTDATA" --output "$out/results"
```

For an interactive run, add `--serve` to the fixture command and launch the player
using the printed `--loopback-player PORT` arguments. The process uses the same
Japanese font settings as the desktop app.

The smoke test requires Xvfb, xdotool, ImageMagick, and Pillow. It starts its own
loopback server and a paced virtual ALSA sink. FFmpeg and FFprobe run offline
during fixture generation and the pixel comparison. Application playback uses the
existing pure V AVC and AAC decoders, V's TCP API, and Sokol output via the platform
audio API. The synthetic mode has a fixed VOD index and purpose-built preroll. Live
playlist updates, arbitrary sources, and encrypted media are outside this mode.

## Bounds and failure behavior

| Item | Limit |
| --- | ---: |
| Manifest entries | 40 |
| Outstanding network/decode jobs and mailbox results | One job with one result slot |
| Decoded YUV pictures, including staging | 12 at 640×360 (4,147,200 bytes) |
| UI RGBA upload scratch | 1 at 640×360 (921,600 bytes) |
| PCM ring | 230,400 stereo frames (921,600 bytes) |
| PCM staged with a decoded segment | 76,800 stereo frames (307,200 bytes) |
| HTTP fragment body and demuxed sample copies | 256 KiB each |

These application payload limits describe retained data. Peak process RSS also
includes the codec scratch space, GC heap, UI fonts, texture uploads, and software
graphics driver. PCM queue telemetry samples occupancy immediately after accepting
a segment. The audio clock measures frames submitted to the sink, which can lead
physical output by the device's buffer latency. Pause can finish an in-flight
callback block.

A missing complete audio period holds the media cursor and shows buffering. A valid
late response resumes the same generation. A truncated or timed-out response
enters an error state, and the play control retries from the indexed position.
Read attempts check cancellation every 100 ms with a three-second response
deadline. The underlying V TCP connect has its own deadline. Seeking joins audio
and retires the old image before a new one is drawn. During a drag, the previous
picture stays paused until the seek is committed.

## Original RGBA queue verification

These figures describe `aa31b346535d0f64f1f1a0179cee7bccc86df600`.
The YUV queue measurements are in [incremental playback verification](resumed-playback.md).

The first two-slot trial played all 80 pictures and delivered all source PCM in
order. It inserted eight 1,024-frame silent periods near 27.2 s when one decode
job ran late. The deliberately held final segment also caused buffering in that
trial. A repeat with the final gate released earlier completed with no interior
silence. The three-slot scheduler adds one fixed prefetch segment to give
occasional slow decode jobs more headroom.

Linux x86-64, V 0.5.2, GCC 14.2.0, default GC, Xvfb with software rendering,
and paced virtual ALSA passed the final 32-second run. Fixture generation used
FFmpeg 7.1.5, and the app was built with `-prod -cflags '-fno-lto'`. The first
picture appeared 1.153 s after the first media GET. The final segment completed
its HTTP response 27.954 s after that first picture. All 20 requests stayed
within the indexed prefetch window and all 80 pictures appeared in PTS order.
The sink accepted all 1,536,000 stereo frames with zero missing, mismatched, or
inserted interior PCM. It wrote one initial and five trailing silent device
periods around the media. The independent per-GOP AAC decoder also matched
continuous V decoding for every source PCM sample.

Peak queue samples were 12 RGBA pictures and 171,008 stereo PCM frames. Peak
player RSS was 268,928 KiB (262.6 MiB), and sampled RSS stayed near that peak
from segment 14 through the end. Separate fault cases verified pause and
resume, same-generation recovery at the 1.6 s boundary, stale-result rejection
on a seek after a stall at 3.2 s, and retry after truncation. A paused seek to
19.800 s selected the intended reference B picture. Its decoded RGBA matched
the source hash exactly, and 99.84% of pixels inside the displayed video
rectangle matched the offline pixel comparison.

Other trial runs on the same Cloud host buffered when a decode job took longer
than the remaining PCM headroom. A forced late final response also produced a
short controlled stall. The uninterrupted run shows the scheduler can deliver
continuous PCM under the tested timing. Repeatability varies with host
throughput. The Windows workflow builds the x64 desktop app and runs the
transport, generation and ring tests. Windows GUI playback, physical audio
latency and real-service media remain outside this verification.
