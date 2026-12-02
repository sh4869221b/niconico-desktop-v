"""Provide a real-time paced synthetic ALSA sink for the 48 kHz stereo fixture."""
from contextlib import contextmanager
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Event, Thread
import os
import time

BYTES_PER_SECOND = 48_000 * 2 * 4  # 48 kHz, interleaved stereo float32


def drain(fifo, stop):
    with open_fifo(fifo) as fd:
        deadline = time.monotonic()
        while not stop.is_set():
            try:
                data = os.read(fd, 4096)
            except BlockingIOError:
                data = b""
            if data:
                deadline = max(deadline, time.monotonic()) + len(data) / BYTES_PER_SECOND
                stop.wait(max(0.0, deadline - time.monotonic()))
            else:
                stop.wait(0.002)


@contextmanager
def open_fifo(fifo):
    fd = os.open(fifo, os.O_NONBLOCK | os.O_RDONLY)
    try:
        yield fd
    finally:
        os.close(fd)


@contextmanager
def paced_alsa():
    with TemporaryDirectory(prefix="niconico-perf-alsa-") as directory:
        fifo = Path(directory) / "pcm"
        os.mkfifo(fifo)
        config = Path(directory) / "alsa.conf"
        config.write_text(f'pcm.perf_null {{ type null }}\n'
                          f'pcm.!default {{ type file slave.pcm "perf_null" file "{fifo}" format "raw" }}\n')
        stop = Event()
        thread = Thread(target=drain, args=(fifo, stop), daemon=True)
        thread.start()
        try:
            yield config
        finally:
            stop.set()
            thread.join()
