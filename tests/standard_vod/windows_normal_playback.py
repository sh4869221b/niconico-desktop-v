"""Compare one native synthetic clip through both local playback entry points."""
from argparse import ArgumentParser
from hashlib import sha256
from pathlib import Path
import re
import subprocess

from local_headless import check_playback, launch
from x264_local_coverage import COMPAT, FPS, MOTION, generate


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('baseline', type=Path)
    parser.add_argument('candidate', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    root = args.output.resolve()
    root.mkdir()
    # The repository generator wraps the original x264 access units in local
    # split HLS alongside separately generated AAC.
    clip = generate(root / 'clip', MOTION, 'medium', 'bframes=0')
    native = (root / 'clip' / 'native.mp4').read_bytes()
    version = re.search(rb'x264 - core \d+ r\d+ [0-9a-f]+', native)
    print(subprocess.check_output(['ffmpeg', '-version'], text=True).splitlines()[0], flush=True)
    print(f'Native MP4 SHA-256 {sha256(native).hexdigest()}; {version.group().decode() if version else "x264 revision unavailable"}', flush=True)
    for label, app in [('baseline', args.baseline), ('candidate', args.candidate)]:
        pcm = root / f'{label}.f32le'
        result = launch(app.resolve(), clip.master, pcm, COMPAT)
        print(f'{label} playback exit={result.returncode}', flush=True)
        if result.returncode:
            diagnostic = pcm.with_suffix('.f32le.error')
            print(diagnostic.read_text(encoding='utf-8') if diagnostic.exists() else result.stderr, flush=True)
            if label == 'candidate':
                raise SystemExit(result.returncode)
        else:
            check_playback(pcm, clip.pictures, clip.stereo_pcm, FPS)


if __name__ == '__main__':
    main()
