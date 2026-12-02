"""Capture the reference-B player's synthetic stereo output with paced virtual ALSA."""

from argparse import ArgumentParser
from pathlib import Path
import json
import os
import select
import subprocess
import time

from capture_pcm import PERIOD, capture, rows


def capture_rate(args, rate, backend):
    folder = args.output / str(rate)
    folder.mkdir()
    with capture(folder, rate, "paced") as config, (folder / "errors.log").open("wb") as errors:
        env = dict(
            os.environ, NICONICO_UI_FONT=str(args.font), ALSA_CONFIG_PATH=str(config),
            LIBGL_ALWAYS_SOFTWARE="1", LP_NUM_THREADS="2",
            LD_PRELOAD=str(backend), NICO_BACKEND_PCM=str(folder / "backend.pcm"),
            NICO_BACKEND_TIMES=str(folder / "backend.tsv"), NICO_PACED_RATE=str(rate),
        )
        payload = dict(id="demo-005" if rate == 48000 else "demo-006",
                       title=f"Synthetic reference B {rate}", fixture=True, watch_ticket=1)
        child = subprocess.Popen([args.binary, "--player"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                 stderr=errors, env=env)
        try:
            child.stdin.write((json.dumps(payload) + "\n").encode())
            child.stdin.flush()
            output = b""
            deadline = time.monotonic() + 20
            while b"niconico-watch-started 1\n" not in output:
                if time.monotonic() >= deadline or child.poll() is not None:
                    raise RuntimeError(f"Player did not start {rate} Hz fixture, see {folder / 'errors.log'}")
                readable, _, _ = select.select([child.stdout], [], [], 0.2)
                if readable:
                    output += os.read(child.stdout.fileno(), 4096)
            # Wait for the 4 pictures, AAC priming and all backend buffers to drain.
            time.sleep(0.6)
            child.stdin.close()
            if child.wait(timeout=8) != 0:
                raise RuntimeError(f"Player failed for {rate} Hz")
        finally:
            if child.poll() is None:
                child.kill()
                child.wait(timeout=5)

    captured = (folder / "captured.pcm").read_bytes()
    writes = rows(folder / "backend.tsv")
    if (not writes or not all(request == got == PERIOD for _, _, request, got in writes)
            or len(captured) != len(writes) * PERIOD * 8
            or captured != (folder / "backend.pcm").read_bytes()):
        raise ValueError(f"Virtual ALSA did not accept every period at {rate} Hz")
    (args.output / f"{rate}.pcm").write_bytes(captured)
    print(f"{rate} Hz: {len(writes)} periods accepted by virtual ALSA", flush=True)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--binary", required=True, type=Path)
    parser.add_argument("--font", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    args.output = args.output.resolve()
    args.binary = args.binary.resolve()
    args.font = args.font.resolve()
    args.output.mkdir(parents=True)
    backend = args.output / "backend.so"
    subprocess.run(["gcc", "-O2", "-Wall", "-Wextra", "-Werror", "-shared", "-fPIC",
                    "-o", backend, Path(__file__).with_name("trace_backend.c"), "-ldl"], check=True)
    for rate in (44100, 48000):
        capture_rate(args, rate, backend)


if __name__ == "__main__":
    main()
