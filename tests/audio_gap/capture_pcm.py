"""Trace the synthetic player's submitted and virtual ALSA PCM on Linux."""
from argparse import ArgumentParser
from contextlib import contextmanager
import json
import os
from pathlib import Path
import select
import statistics
import subprocess
from shutil import copy2, copytree
from threading import Event, Thread
import time

ROOT = Path(__file__).resolve().parents[2]
APP = Path('cmd/niconico-desktop-v')
FRAME = 8
PERIOD = 1024

@contextmanager
def capture(folder, rate, mode):
    raw = folder / 'captured.pcm'
    config = folder / 'alsa.conf'
    use_fifo = mode in ('fifo', 'paced-fifo')
    if use_fifo:
        sink = folder / 'fifo'
        os.mkfifo(sink)
        fd = os.open(sink, os.O_NONBLOCK | os.O_RDONLY)
        stop = Event()
        def read_capture():
            deadline = time.monotonic()
            with raw.open('wb') as output:
                while True:
                    try:
                        data = os.read(fd, 4096)
                    except BlockingIOError:
                        data = b''
                    if not data and stop.is_set():
                        break
                    if data:
                        output.write(data)
                        deadline = max(deadline, time.monotonic()) + len(data) / (rate * FRAME)
                        stop.wait(max(0, deadline - time.monotonic()))
                    else:
                        stop.wait(.002)
        reader = Thread(target=read_capture)
        reader.start()
    else:
        sink = raw
    config.write_text(f'pcm.probe_null {{ type null }}\n'
                      f'pcm.!default {{ type file slave.pcm "probe_null" file "{sink}" format "raw" }}\n')
    try:
        yield config
    finally:
        if use_fifo:
            stop.set()
            reader.join(2)
            os.close(fd)
            assert not reader.is_alive()

def trial(args, rate, mode, folder):
    folder.mkdir()
    identifier = 'demo-005' if rate == 48000 else 'demo-006'
    with capture(folder, rate, mode) as config, (folder / 'errors.log').open('wb') as errors:
        env = dict(
            os.environ, DISPLAY=args.display, LIBGL_ALWAYS_SOFTWARE='1', LP_NUM_THREADS='2',
            NICONICO_UI_FONT=str(args.font), ALSA_CONFIG_PATH=str(config),
            XDG_CONFIG_HOME=str(folder / 'config'), XDG_DATA_HOME=str(folder / 'data'),
            XDG_CACHE_HOME=str(folder / 'cache'), LD_PRELOAD=str(args.output / 'backend.so'),
            NICO_SUBMITTED_PCM=str(folder / 'submitted.pcm'),
            NICO_SUBMITTED_TIMES=str(folder / 'submitted.tsv'),
            NICO_BACKEND_PCM=str(folder / 'backend.pcm'),
            NICO_BACKEND_TIMES=str(folder / 'backend.tsv'),
            NICO_PACED_RATE=str(rate if mode != 'fifo' else 0),
        )
        p = subprocess.Popen([args.output / 'probe', '--player'], env=env,
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors)
        try:
            payload = dict(id=identifier, title='Synthetic audio trace', fixture=True, watch_ticket=1)
            p.stdin.write((json.dumps(payload)+'\n').encode())
            p.stdin.flush()
            data = b''
            until = time.monotonic()+12
            while b'niconico-watch-started 1\n' not in data:
                assert time.monotonic() < until and p.poll() is None, data
                readable, _, _ = select.select([p.stdout], [], [], .2)
                if readable:
                    data += os.read(p.stdout.fileno(), 4096)
            time.sleep(.75)
            p.stdin.close()
            assert p.wait(timeout=8) == 0
        finally:
            if p.poll() is None:
                p.kill()
                p.wait(timeout=3)

def rows(path):
    return [tuple(map(int, line.split())) for line in path.read_text().splitlines()]

def analyze(rate, mode, folder):
    submitted = (folder/'submitted.pcm').read_bytes()
    backend = (folder/'backend.pcm').read_bytes()
    captured = (folder/'captured.pcm').read_bytes()
    assert backend == captured, (folder, len(backend), len(captured))
    pushes = rows(folder/'submitted.tsv')
    writes = rows(folder/'backend.tsv')
    assert writes and all(request == got == PERIOD for _,_,request,got in writes)
    assert sum(got for *_,got in pushes) * FRAME == len(submitted)
    assert len(writes)*PERIOD*FRAME == len(backend)
    assert len(submitted) // FRAME == (20480 if rate == 48000 else 19456)
    leading, trailing, inserted, before_missing, missing = compare_blocks(
        submitted, backend, PERIOD * FRAME,
    )
    gaps = []
    epoch = next(row[0] - row[2] for row in pushes if row[2] > 0)
    for block_index, consumed in inserted:
        # The ALSA loop fills its next buffer after the previous write.
        read = writes[block_index - 1][1]
        accepted_before = sum(row[-1] for row in pushes if row[1] <= read)
        accepted_possible = sum(row[-1] for row in pushes if row[0] <= read)
        gaps.append((consumed * PERIOD, round((read - epoch) / 1e6, 3),
                     max(0, accepted_before - consumed * PERIOD),
                     max(0, accepted_possible - consumed * PERIOD)))
    intervals = [(b[0]-a[0])/1e6 for a,b in zip(writes,writes[1:])]
    print(f'{mode:10} {rate} {folder.name}: lead={leading * PERIOD} gap={len(gaps) * PERIOD} '
          f'tail={trailing * PERIOD} silence-before-missing={before_missing * PERIOD} '
          f'missing={missing * PERIOD}; '
          f'call interval min/median={min(intervals):.3f}/{statistics.median(intervals):.3f} ms; '
          f'gaps={gaps}', flush=True)

def compare_blocks(submitted, observed, size):
    """Classify added silence, including zeros before an undelivered suffix."""
    if size <= 0 or not submitted or len(submitted) % size or len(observed) % size:
        raise ValueError('PCM must contain complete buffers')
    source = [submitted[i:i + size] for i in range(0, len(submitted), size)]
    blank = bytes(size)
    if blank in source:
        raise ValueError('The fixture cannot distinguish added silence from a silent source buffer')
    position = leading = trailing = 0
    interior = []
    pending = []
    for offset in range(0, len(observed), size):
        buffer = observed[offset:offset + size]
        if position < len(source) and buffer == source[position]:
            interior.extend(pending)
            pending.clear()
            position += 1
        elif buffer != blank:
            raise ValueError(f'PCM differs at output buffer {offset // size}')
        elif position == 0:
            leading += 1
        elif position == len(source):
            trailing += 1
        else:
            pending.append((offset // size, position))
    return leading, trailing, interior, len(pending), len(source) - position


def instrument(path):
    source = path.read_text()
    for before, after in (
        ('import sokol.audio', 'import sokol.audio\n\timport os\n\timport time'),
        ('active bool', 'active bool\n\ttrace_samples os.File\n\ttrace_times os.File'),
        ('\t\taudio.setup(',
         "\t\tsink.trace_samples = os.create(os.getenv('NICO_SUBMITTED_PCM')) or { panic(err) }\n"
         "\t\tsink.trace_times = os.create(os.getenv('NICO_SUBMITTED_TIMES')) or { panic(err) }\n"
         '\t\taudio.setup('),
        ('count := min_int(want, audio.expect())',
         'expect := audio.expect()\n\t\tcount := min_int(want, expect)\n'
         '\t\tstamp := time.sys_mono_now()\n\t\tmut accepted := 0\n\t\tbefore := sink.queue.sent'),
        ('sink.queue.sent += audio.push(samples.data, count)',
         'accepted = audio.push(samples.data, count)\n'
         '\t\t\tif accepted > 0 {\n'
         '\t\t\t\tsink.trace_samples.write_full_buffer(samples.data, usize(accepted * 8)) or { panic(err) }\n'
         '\t\t\t}\n\t\t\tsink.queue.sent += accepted'),
        ('\t\ttail_ns :=',
         "\t\tsink.trace_times.writeln('${stamp} ${time.sys_mono_now()} ${elapsed} ${due} ${before} ${expect} ${want} ${count} ${accepted}') or { panic(err) }\n"
         '\t\ttail_ns :='),
        ('\t\t\taudio.shutdown()\n\t\t\tsink.active = false',
         '\t\t\taudio.shutdown()\n\t\t\tsink.trace_samples.close()\n'
         '\t\t\tsink.trace_times.close()\n\t\t\tsink.active = false'),
    ):
        if source.count(before) != 1:
            raise ValueError(f'Expected one instrumentation point for {before!r}')
        source = source.replace(before, after)
    path.write_text(source)


def build(args):
    source = args.output / 'source'
    source.mkdir()
    for folder in ('cmd', 'modules'):
        copytree(ROOT / folder, source / folder)
    copy2(ROOT / 'v.mod', source)
    instrument(source / APP / 'demo_audio.v')
    subprocess.run([
        'gcc', '-O2', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC',
        '-o', args.output / 'backend.so', Path(__file__).with_name('trace_backend.c'), '-ldl',
    ], check=True)
    with (args.output / 'build.log').open('wb') as log:
        subprocess.run([
            args.v, '-cc', 'gcc', '-d', 'demo_audio', '-d', 'demo_360p',
            '-path', 'modules|@vlib|@vmodules', '-o', args.output / 'probe', APP,
        ], cwd=source, env=dict(os.environ, V_C_ERROR_BUG_REPORT_DISABLED='1'),
           stdout=log, stderr=subprocess.STDOUT, check=True)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('--v', type=Path, required=True)
    parser.add_argument('--font', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True, help='A new local results directory')
    parser.add_argument('--display', default=os.getenv('DISPLAY'))
    parser.add_argument('--runs', type=int, default=3)
    parser.add_argument('--mode', action='append', choices=('fifo', 'paced-fifo', 'paced'))
    args = parser.parse_args()
    if not args.display or args.runs < 1:
        parser.error('a local X display and at least one run are required')
    args.v, args.font, args.output = (path.resolve() for path in (args.v, args.font, args.output))
    args.output.mkdir()
    build(args)
    for mode in args.mode or ('fifo', 'paced-fifo'):
        for index in range(args.runs):
            for rate in (44100, 48000):
                folder = args.output / f'{mode}-{rate}-{index}'
                trial(args, rate, mode, folder)
                analyze(rate, mode, folder)


if __name__ == '__main__':
    main()
