"""Verify local HLS through the app's bounded split-VOD worker without GUI or audio devices."""

from argparse import ArgumentParser
import os
from pathlib import Path
import shutil
import subprocess

import numpy as np

from local_gui import BYTES, RATE, fixture

FLAG = '--local-split-vod-check'


def launch(exe, master, pcm, *flags):
    return subprocess.run([exe, FLAG, master, pcm, *flags], capture_output=True, text=True,
                          encoding='utf-8', errors='replace', timeout=55)


def verify(exe, root, fps, pictures, nested):
    root.mkdir()
    master, ref, expected = fixture(root, fps, pictures, nested)
    pcm = root / 'actual.f32le'
    result = launch(exe, master, pcm)
    assert result.returncode == 0, (result.stdout, result.stderr)
    check_playback(pcm, ref, expected, fps)
    return master


def check_playback(pcm, ref, expected, fps):
    trace = pcm.with_suffix('.f32le.trace').read_text(encoding='ascii').splitlines()
    played = []
    ends = []
    for line in trace:
        if line.startswith('local frame '):
            _, _, at, end, digest = line.split()
            played.append((int(at), digest))
            ends.append(int(end))
    mismatch = next(((received, wanted) for received, wanted in zip(played, ref)
                     if received != wanted), None)
    assert played == ref, (len(played), len(ref), mismatch)
    assert ends == [at + RATE // fps for at, _ in ref]
    observed = np.frombuffer(pcm.read_bytes(), '<f4')
    expected = np.frombuffer(expected, '<f4')
    assert observed.size == expected.size
    scaled = observed.astype(np.float64) / (0.75 / 32768)
    assert np.all(scaled == np.rint(scaled))
    max_lsb = np.max(np.abs(observed - expected)) / (0.75 / 32768)
    assert max_lsb <= 1, max_lsb
    assert f'local complete {observed.nbytes // BYTES}' in trace
    print(f'local {fps} fps: {len(ref)} PTS/RGBA, {observed.nbytes // BYTES} stereo PCM frames, '
          f'max delta {max_lsb:g} LSB', flush=True)


def reject(exe, root, master, label):
    pcm = root / (label.replace(' ', '-') + '.f32le')
    result = launch(exe, master, pcm)
    assert result.returncode == 1, (label, result.returncode, result.stdout, result.stderr)
    assert pcm.with_suffix('.f32le.error').read_text(encoding='utf-8').strip(), label
    assert pcm.with_suffix('.f32le.trace').stat().st_size == 0, label
    assert pcm.stat().st_size == 0, label
    print(f'local rejection: {label}', flush=True)


def fixture_rejections(exe, root, master):
    for case in ('external', 'traversal', 'protected', 'broken', 'directory', 'hardlink'):
        folder = root / case
        data = folder / 'src'
        shutil.copytree(master.parent, data)
        selected = data / master.name
        video = data / 'sessions/video/main.m3u8'
        segment = video.parent / 'chunks/part-00.m4s'
        if case in ('external', 'traversal'):
            bad = 'https://example.invalid/video.m3u8' if case == 'external' else '../video.m3u8'
            selected.write_text(selected.read_text().replace('sessions/video/main.m3u8', bad))
        elif case == 'protected':
            video.write_text(video.read_text().replace('#EXT-X-MAP',
                             '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="key"\n#EXT-X-MAP'))
        elif case == 'broken':
            segment.write_bytes(segment.read_bytes()[:-1])
        elif case == 'directory':
            segment.unlink()
            segment.mkdir()
        else:
            os.link(segment, folder / 'outside.m4s')
        reject(exe, folder, selected, case)


def junction(path, target):
    subprocess.run(['cmd.exe', '/d', '/c', 'mklink', '/J', str(path), str(target)],
                   check=True, capture_output=True)


def windows_rejections(exe, root, master):
    folder = root / 'windows-namespace'
    folder.mkdir()
    for label, path in (
        ('UNC', r'\\example.invalid\media\master.m3u8'),
        ('device namespace', r'\\.\pipe\master.m3u8'),
        ('extended path', '\\\\?\\' + str(master)),
        ('alternate data stream', str(master) + ':hidden.m3u8'),
        ('reserved name', master.with_name('CON.m3u8')),
        ('trailing-dot parent', master.parent.with_name(master.parent.name + '.') / master.name),
    ):
        reject(exe, folder, path, label)
    alias = folder / 'parent junction'
    junction(alias, master.parent)
    try:
        reject(exe, folder, alias / master.name, 'selected parent junction')
    finally:
        alias.rmdir()

    data = folder / 'nested'
    shutil.copytree(master.parent, data)
    lane = data / 'sessions/video'
    target = folder / 'outside-lane'
    lane.rename(target)
    junction(lane, target)
    try:
        reject(exe, folder, data / master.name, 'nested junction')
    finally:
        lane.rmdir()


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    exe, root = args.app.absolute(), args.output.absolute()
    root.mkdir()
    master = verify(exe, root / 'nested-25', 25, 64, True)
    verify(exe, root / 'flat-30', 30, 48, False)
    fixture_rejections(exe, root, master)
    if os.name == 'nt':
        windows_rejections(exe, root, master)


if __name__ == '__main__':
    main()
