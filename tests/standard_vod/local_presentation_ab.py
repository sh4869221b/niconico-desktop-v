"""Run equal-input Linux GUI diagnostics with a real callback and virtual ALSA sink."""

from argparse import ArgumentParser, Namespace
from hashlib import sha256
from pathlib import Path
import shutil
import subprocess

from local_gui import TESTS, display, enter, fixture, player, positive, wait_for
from native_windows_pacing import verify_inputs


def record_rejection(args, screen, master, output, expected):
    output.mkdir()
    with player(args, output, screen) as (proc, env, window):
        wait_for(proc, output, 'マスタープレイリストを選択')
        enter(env, window, master, False)
        wait_for(proc, output, '取得・復号エラー')
    trace = (output / 'player.log').read_text().splitlines()
    errors = [line for line in trace if '取得・復号エラー:' in line]
    assert len(errors) == 1 and errors[0].endswith(expected), trace
    assert not any(line.startswith(('split picture ', 'split fetch ')) for line in trace), trace
    print(f'{output.name}: {errors[0]}', flush=True)


def single_variant_control(original, target):
    # Drop only the extra audio-only variant advertisement. Keep the regular
    # external audio group and copy every media file byte-for-byte.
    shutil.copytree(original.parent, target)
    master = target / original.name
    lines = master.read_text(encoding='ascii').rstrip().splitlines()
    assert lines[-2].startswith('#EXT-X-STREAM-INF:')
    assert 'CODECS="mp4a.40.2"' in lines[-2] and lines[-1] == 'lane-Tone.m3u8'
    master.write_text('\n'.join(lines[:-2]) + '\n', encoding='ascii')
    return master


def observe_framebuffer(args, screen, master, output):
    """Sample the existing UI marker from X11 in a separate correctness trial."""
    output.mkdir()
    with player(args, output, screen) as (proc, env, window):
        wait_for(proc, output, 'マスタープレイリストを選択')
        with subprocess.Popen([
                'ffmpeg', '-nostdin', '-v', 'error', '-f', 'x11grab', '-framerate', '60',
                '-window_id', window, '-i', screen, '-vf', 'crop=78:8:12:4:exact=1',
                '-pix_fmt', 'rgb24', '-threads', '1', '-t', '3', '-f', 'rawvideo', '-'],
                env=env | {'LD_PRELOAD': ''}, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as grab:
            enter(env, window, master, False)
            wait_for(proc, output, '再生完了')
            pixels, errors = grab.communicate(timeout=8)
            assert grab.returncode == 0, errors.decode(errors='replace')
    anchor = bytes((255, 0, 255))
    stride = 78 * 8 * 3
    ids = []
    assert len(pixels) % stride == 0
    for offset in range(0, len(pixels), stride):
        point = offset + (4 * 78 + 3) * 3
        swatches = [pixels[point + i * 18:point + i * 18 + 3] for i in range(13)]
        bits = swatches[1:-1]
        if swatches[0] == swatches[-1] == anchor and all(
                bit in (b'\0' * 3, b'\xff' * 3) for bit in bits):
            marker = sum((1 << i) for i, bit in enumerate(bits) if bit == b'\xff' * 3)
            if marker and (not ids or marker != ids[-1]):
                ids.append(marker)
    commits = {int(line.split()[1]) for line in (output / 'ui.log').read_text().splitlines()
               if line.startswith('commit ')}
    assert ids and ids == sorted(set(ids)) and set(ids) <= commits, (ids, commits)
    print(f'{output.name}: {len(ids)} distinct playback markers in X11 capture '
          f'({len(commits)} draw commits)', flush=True)


def main():
    parser = ArgumentParser(description=__doc__)
    for name in ('normal', 'nocache', 'font', 'fixtures', 'output'):
        parser.add_argument(f'--{name}', type=Path, required=True)
    parser.add_argument('--observe-x11', action='store_true')
    cfg = parser.parse_args()
    verify_inputs(cfg.fixtures.resolve())
    for mode in ('normal', 'nocache'):
        print(f'{mode} app SHA-256 {sha256(getattr(cfg, mode).read_bytes()).hexdigest()}', flush=True)
    home = cfg.output.resolve()
    home.mkdir()
    subprocess.run(['gcc', '-O2', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC',
                    '-o', home / 'backend.so', TESTS / 'audio_gap' / 'trace_backend.c',
                    '-ldl'], check=True)
    inputs = home / 'control-fixture'
    inputs.mkdir()
    master, refs, pcm = fixture(inputs, 30, 48, False)
    originals = [cfg.fixtures.resolve() / f'720-{gop}s-motion/hls/master.m3u8'
                 for gop in (2, 4)]
    controls = [single_variant_control(original, home / f'720-{gop}s-master-control')
                for original, gop in zip(originals, (2, 4), strict=True)]
    with display(home) as screen:
        for mode in ('normal', 'nocache'):
            args = Namespace(player=getattr(cfg, mode).resolve(), font=cfg.font.resolve(),
                             output=home, require_complete_images=False, ui_trace=True)
            for gop, original, control in zip((2, 4), originals, controls, strict=True):
                record_rejection(args, screen, original, home / f'{mode}-720-{gop}s',
                                 'ローカル HLS は映像と外部音声が各 1 系統の素材に限定されます。')
                record_rejection(args, screen, control, home / f'{mode}-720-{gop}s-variant-control',
                                 'unsupported MP4 box: edts')
        for index, mode in enumerate(('normal', 'nocache', 'nocache', 'normal'), start=1):
            args.player = getattr(cfg, mode).resolve()
            positive(args, home / f'{index}-{mode}-360-control', screen, master, refs, pcm, False)
        if cfg.observe_x11:
            for mode in ('normal', 'nocache'):
                args.player = getattr(cfg, mode).resolve()
                observe_framebuffer(args, screen, master, home / f'{mode}-360-framebuffer')


if __name__ == '__main__':
    main()
