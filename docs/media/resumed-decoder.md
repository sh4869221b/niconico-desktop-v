# Fitting the strict AVC decoder into the app

The app starts at `bdb04b778eab7e31dc5b03f286428120f43bba9a`. The worker target is
`6f323154449c2cec3fec5535696173adb117e27a`. Their Git merge base is
`0d6319e`, and the app already contains the production AVC files through
`f712cc1`. Ordered ports preserve the app's MP4 ownership changes, AAC, and V
0.5.2 test corrections.

| Worker commit | Strict dependency |
| --- | --- |
| `b941d2d` | Two list 0 entries, explicit and spatial reference selection |
| `66f380d` | Atomic single short-term removal in P |
| `fb56ca7` | Two short-term removals in reference B |
| `3df165e` | Shared bounded removal parser and commit in P and B |
| `25b3201` | Three past references in list 0 for bounded reference B |
| `6f323154` | One earlier non-reference B with two future references in list 1 |

The P/B changes keep their original strict CABAC bin budget. The app retains
its existing diagnostic alignment option and default strict stop and
alignment checks. This branch omits `c11682d` and `0637363`, which add separate
alignment and dense-IDR opt-ins and their associated corpus. It takes no
later high-density P changes. The strict eight-image sample, malformed
counterexamples and exact coded/visible pixel comparisons do not use those
options. The dispatcher invalidates the early and late B bookkeeping when it
commits a reference. Failed attempts leave the previous DPB and bookkeeping
available for retry.

The existing `new_avc_decoder(track)` and `decode(sample)` API is unchanged.
The decoder owns its coded references, and cropped output has independently
allocated visible planes. The app's demuxer still owns its copied sample
bytes. The one-shot fixture hands AVCs to the decoder in DTS order and
sorts finished display images by PTS. For the new 30 fps fixture DTS ticks
are `0,1,2,3,4,5,6,7`, and the corresponding PTS ticks are
`0,4,2,1,3,7,5,6`. The earlier B is presented before the reference B it used.
The source signals a reorder depth of two. Seeking in this fixture chooses
from the completed display list and restarts the AAC output at the matching
position. A new clip starts a separate decoder and playback generation.

The existing loopback path continues to take independent four-picture GOPs at
5 ticks per second, with a new decoder for each GOP and a fixed three-slot
presentation window. A committed seek cancels the previous generation and
restarts from the target GOP. The eight-picture file is exercised via the
finite `--fixture` entry. It does not widen the loopback layout, its memory
or HTTP bounds, or its real-time throughput claim. Windows CI covers the
noninteractive decoding, ordering, seek selection and x64 build. Physical
Windows audio, ordinary-cadence loopback GUI and real service playback remain
outside this verification.

## Reproduce the strict fixture

Use V 0.5.2 and the [pinned official UI](incremental-loopback.md). FFmpeg 7.1.5
and x264 r3108 are used offline. The generator checks the original native MP4
hash and compares every AVC packet before and after adding AAC. Playback
uses the app's pure V AVC and AAC decoders.

```sh
out="$(mktemp -d)"
export NICO_AVC_ACCESS_UNIT_TESTDATA="$out/avc"
python3 -B modules/media/testdata/avc_access_unit/generate.py "$NICO_AVC_ACCESS_UNIT_TESTDATA"
python3 -B cmd/niconico-desktop-v/fixtures/generate_reference_b.py --earlier-b \
  --references "$NICO_AVC_ACCESS_UNIT_TESTDATA" "$out/mux"
v -cc gcc -d media_reference modules/media/avc_access_unit_test.v
vpath="$PWD/modules|@vlib|@vmodules"
v -cc gcc -d demo_audio -d demo_earlier_b -path "$vpath" cmd/niconico-desktop-v/player_test.v
v -cc gcc -d demo_audio -d demo_earlier_b -path "$vpath" -o "$out/player" cmd/niconico-desktop-v
"$out/player" --fixture
```

In the fixture catalog, open the 48 kHz or 44.1 kHz synthetic A/V demo. The
[32-second loopback checks](incremental-loopback.md#reproduce-on-linux) use the
original loopback generator and strict stream path.
