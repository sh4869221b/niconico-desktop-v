"""Verify the candidate with native Windows and portable r3108 synthetic AVC."""

from argparse import ArgumentParser
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import subprocess
import time

from local_headless import check_playback, launch
from windows_presentation import Desktop, Screen, Trace, wait
from x264_local_coverage import (ALIGNMENT_ERROR, COMPAT, COMPAT_REJECTIONS, FPS, MOTION, PICTURES,
                                 RATE, SCROLL, SURVEY, damage_final_slice_byte, encode_native,
                                 generate, reject)

IP = (('motion-ip', MOTION, 'medium', 'bframes=0:ref=1', ALIGNMENT_ERROR),
      ('scroll-ip', SCROLL, 'medium', 'bframes=0:ref=1', ALIGNMENT_ERROR))
OVERSIZED = {f'oversized-{width}x{height}': (width, height) for width, height in ((1280, 720), (1920, 1080))}
CASES = (*SURVEY, *IP, *((name, f'color=s={width}x{height}:r=25', 'medium', 'bframes=0:ref=1', '')
                        for name, (width, height) in OVERSIZED.items()))
COMPLETE = '再生完了'
REFERENCE_CASE = 'motion-no-b'
REFERENCE_REJECTION = 'AVC P active reference count exceeds the sequence budget'


def report(**row):
    print(json.dumps(row, ensure_ascii=True), flush=True)


def provenance(video):
    data = video.read_bytes()
    version = re.search(rb'x264 - core \d+ r\d+ [0-9a-f]+', data)
    assert version, 'missing x264 encoder signature'
    return {'sha256': sha256(data).hexdigest(), 'x264': version.group().decode('ascii')}


def ffmpeg_version():
    return subprocess.check_output(['ffmpeg', '-version'], text=True).splitlines()[0]


def prepare(root):
    root.mkdir()
    manifest = {}
    for name, source, preset, params, _ in CASES:
        video = root / f'{name}.mp4'
        encode_native(video, source, preset, params)
        entry = provenance(video)
        assert entry['x264'] == 'x264 - core 164 r3108 31e19f9', entry
        manifest[name] = entry
        report(fixture=name, ffmpeg=ffmpeg_version(), **entry)
    (root / 'manifest.json').write_text(json.dumps({'ffmpeg': ffmpeg_version(), 'fixtures': manifest}),
                                        encoding='ascii')


def accept(app, fixture, output):
    result = launch(app, fixture.master, output, COMPAT)
    if result.returncode != 0:
        error = output.with_suffix('.f32le.error')
        raise AssertionError(error.read_text(encoding='utf-8') if error.exists() else result.stderr)
    check_playback(output, fixture.pictures, fixture.stereo_pcm, FPS)


def invalid_mode(app, arguments):
    result = subprocess.run([app, *arguments], stdin=subprocess.DEVNULL,
                            capture_output=True, text=True, timeout=5)
    diagnostic = (result.stderr + result.stdout).strip()
    # The Windows GUI executable can exit before a console stream is visible.
    # Record the actual exit independently, and check any captured diagnostic.
    assert result.returncode == 1, (result.returncode, diagnostic)
    if os.name != 'nt' or diagnostic:
        assert '--local-split-vod' in diagnostic, diagnostic
    return {'exit_code': result.returncode, 'diagnostic_observed': bool(diagnostic)}


def screen_smoke(app, font, fixture, folder):
    folder.mkdir()
    trace = Trace(folder / 'frames.tsv')
    desktop = Desktop()
    screen = Screen(desktop)
    window = None
    env = dict(os.environ, NICONICO_UI_FONT=str(font), NICO_LOCAL_VOD_UI_TRACE=str(trace.path),
               NICO_LOCAL_VOD_UI_SOFTWARE_CLOCK='1')
    process = subprocess.Popen([app, '--local-split-vod', COMPAT], env=env,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        window = wait(process, trace, lambda: desktop.window(process), 12)
        ready = wait(process, trace, lambda: trace.last('ready'), 7) if window else None
        assert ready and float(ready[-1]) == 1, 'missing 100% DPI window'
        desktop.user.SetForegroundWindow(window)
        x, y, open_x, open_y, *_ = map(int, ready[:-1])
        desktop.click(window, x, y)
        for char in str(fixture.master):
            desktop.post(window, 0x0102, ord(char), 1)
        desktop.click(window, open_x, open_y)
        observed = {}
        deadline = time.monotonic() + 8
        while process.poll() is None and time.monotonic() < deadline:
            number = screen.sample(window)
            if number:
                observed.setdefault(number, time.perf_counter_ns())
            trace.poll()
            stage = trace.last('stage')
            if stage and stage[-1] == COMPLETE:
                break
            time.sleep(.005)
        else:
            raise AssertionError(('short GUI fixture did not finish', trace.last('stage'), process.poll()))
        commits = [list(map(int, row)) for row in trace.events['commit']]
        expected = [pts for pts, _ in fixture.pictures]
        assert commits and [row[0] for row in commits] == sorted({row[0] for row in commits})
        assert all(1 <= number <= PICTURES and at == expected[number - 1] and end == at + RATE // FPS
                   and at <= clock < end for number, at, end, clock, _ in commits)
        confirmed = sum(number in observed and observed[number] >= ns for number, _, _, _, ns in commits)
        assert confirmed, ('no composed video frames observed', screen.counts)
        assert stage[:2] == [str(PICTURES * RATE // FPS)] * 2
        return dict(canvas=len(commits), desktop_lower_bound=confirmed, pcm_frames=int(stage[0]))
    finally:
        if window and process.poll() is None:
            desktop.post(window, 0x0010)
        try:
            process.wait(timeout=6)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=6)
        finally:
            screen.close()


def prove_baseline(app, probe, fixture, root):
    reject(app, fixture, root / 'baseline-strict.f32le', {ALIGNMENT_ERROR})
    reject(app, fixture, root / 'baseline-compat.f32le', {REFERENCE_REJECTION}, COMPAT)
    lane = fixture.master.parent / 'video'
    result = subprocess.run([probe, lane / 'initial.mp4', lane / 'part-00.m4s'],
                            capture_output=True, text=True, encoding='utf-8', errors='replace', timeout=20)
    assert result.returncode == 0, (result.returncode, result.stdout, result.stderr)
    evidence = json.loads(result.stdout)
    assert evidence == {'decoded_prefix': 3, 'first_rejected_picture': 4, 'error': REFERENCE_REJECTION}, evidence
    return evidence


def verify(args):
    root, app = args.output.resolve(), args.app.resolve()
    root.mkdir()
    manifest = None
    if args.sources:
        manifest = json.loads((args.sources / 'manifest.json').read_text(encoding='ascii'))
    report(source=manifest['ffmpeg'] if manifest else ffmpeg_version(), oracle=ffmpeg_version())
    results = []

    def check(name, run):
        try:
            evidence = run() or {}
        except (AssertionError, OSError, subprocess.SubprocessError) as err:
            report(check=name, result='fail', detail=str(err))
            results.append(False)
            return False
        report(check=name, result='pass', **evidence)
        results.append(True)
        return True

    gui_fixtures = {}
    for name, source, preset, params, reason in CASES:
        native = args.sources / f'{name}.mp4' if manifest else None
        if native:
            assert manifest['fixtures'][name] == provenance(native), name
            assert provenance(native)['x264'] == 'x264 - core 164 r3108 31e19f9', name
        dimensions = OVERSIZED.get(name, (640, 360))
        fixture = generate(root / name, source, preset, params, native_source=native, dimensions=dimensions,
                           save_planes=name == REFERENCE_CASE)
        report(fixture=name, **provenance(root / name / 'native.mp4'))
        if name in OVERSIZED:
            check(f'compat-{name}', lambda: reject(app, fixture, root / f'{name}.f32le',
                  {'High AVC CABAC picture exceeds the supported macroblock dimensions',
                   'AVC sequence picture exceeds macroblock limit'}, COMPAT))
            continue
        check(f'strict-{name}', lambda: reject(app, fixture, root / f'strict-{name}.f32le', {reason}))
        if name in COMPAT_REJECTIONS:
            check(f'compat-{name}', lambda: reject(app, fixture, root / f'compat-{name}.f32le',
                                                   {COMPAT_REJECTIONS[name]}, COMPAT))
        if name == REFERENCE_CASE:
            check('baseline-same-packets-fourth-picture',
                  lambda: prove_baseline(args.baseline.resolve(), args.baseline_probe.resolve(), fixture, root))
            if check('compat-motion-no-b-reference', lambda: accept(app, fixture, root / f'{name}.f32le')):
                gui_fixtures[name] = fixture
        if name in {case[0] for case in IP}:
            if check(f'compat-{name}-reference', lambda: accept(app, fixture, root / f'{name}.f32le')):
                gui_fixtures[name] = fixture
        if name == 'motion-ip':
            damaged = damage_final_slice_byte(fixture, root / 'damaged-hls')
            check('compat-extra-byte', lambda: reject(app, damaged, root / 'damaged-tail.f32le',
                  {ALIGNMENT_ERROR, 'invalid AVC CABAC trailing zero words'}, COMPAT))

    for name, flags in (
        ('fixture', ('--fixture', COMPAT)),
        ('split-loopback', ('--split-vod-player', '41000', COMPAT)),
        ('combined-loopback', ('--loopback-player', '41000', COMPAT)),
        ('alone', (COMPAT,)),
        ('duplicate', ('--local-split-vod', COMPAT, COMPAT)),
    ):
        check(f'reject-mode-{name}', lambda: invalid_mode(app, flags))
    report(suite='headless', passed=sum(results), failed=len(results) - sum(results))
    if args.font:
        for name, fixture in gui_fixtures.items():
            check(f'gui-{name}', lambda: screen_smoke(app, args.font.resolve(), fixture, root / f'gui-{name}'))
        report(suite='D3D11', attempted=len(gui_fixtures), expected=len(IP) + 1)
        if len(gui_fixtures) != len(IP) + 1:
            results.append(False)
    return int(not all(results))


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    prep = commands.add_parser('prepare')
    prep.add_argument('output', type=Path)
    run = commands.add_parser('verify')
    run.add_argument('app', type=Path)
    run.add_argument('output', type=Path)
    run.add_argument('--sources', type=Path)
    run.add_argument('--baseline', type=Path, required=True)
    run.add_argument('--baseline-probe', type=Path, required=True)
    run.add_argument('--font', type=Path)
    args = parser.parse_args()
    if args.command == 'prepare':
        prepare(args.output)
    else:
        raise SystemExit(verify(args))
