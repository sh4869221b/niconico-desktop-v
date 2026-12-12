"""Build and verify the Windows local Media Foundation audio check ZIP."""

from argparse import ArgumentParser
from contextlib import redirect_stdout
from hashlib import file_digest
from io import StringIO
from pathlib import Path
import re
import shutil
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from zipfile import ZIP_DEFLATED, ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'tools' / 'toolchain'))
from package_windows_gui import digest, package as package_gui


STAGED = {'NiconicoDesktopV-GUI.exe', 'AudioCheck.exe', 'tone.mp4', 'WebView2Loader.dll',
          'WebView2-LICENSE.txt', 'WebView2-NOTICE.txt'}
GUI_LAUNCHERS = ('Run-GUI.cmd', 'Run-Isolated.cmd', 'Run-Local.cmd')
MANIFEST = 'SHA256SUMS.txt'


def verify(archive, expected, commit):
    with ZipFile(archive) as zipped:
        names = zipped.namelist()
        if len(names) != len(expected) + 1 or set(names) != {*expected, MANIFEST}:
            raise ValueError('Unexpected ZIP members')
        manifest = zipped.read(MANIFEST).decode('utf-8').splitlines()
        if manifest != [f'{sha}  {name}' for name, sha in expected.items()]:
            raise ValueError('Unexpected ZIP manifest')
        if zipped.read('BUILD.txt').decode('utf-8').splitlines()[0] != f'Source {commit}':
            raise ValueError('Unexpected build source revision')
        for name, sha in expected.items():
            with zipped.open(name) as stream:
                if file_digest(stream, 'sha256').hexdigest() != sha:
                    raise ValueError(f'ZIP SHA-256 mismatch for {name}')


def package(args):
    if re.fullmatch(r'[0-9a-f]{40}', args.commit) is None:
        raise ValueError('Expected a full lowercase commit SHA')
    # Compiler/linker side products must never enter the kit. Only copy exact
    # named inputs to a fresh staging directory, even on a case-folding host.
    print('Build directory entries:', sorted(f.name for f in args.stage.iterdir()))
    inputs = STAGED if not args.manual else (STAGED - {'AudioCheck.exe'}) | {'MeasureAudio.exe'}
    files = [args.stage / name for name in sorted(inputs)]
    for file in files:
        if not file.is_file() or file.is_symlink():
            raise ValueError(f'Missing regular input {file.name}')

    with TemporaryDirectory(prefix='nico-audio-package-') as temporary:
        work = Path(temporary)
        stage = work / 'stage'
        stage.mkdir()
        for file in files:
            shutil.copy2(file, stage)

        # Reuse the normal packager for dependency scanning, licenses and build metadata.
        gui_args = SimpleNamespace(**{**vars(args), 'stage': stage, 'zip': work / 'gui.zip'})
        with redirect_stdout(StringIO()):
            package_gui(gui_args)
        for name in GUI_LAUNCHERS:
            (stage / name).unlink()
        shutil.copy2(Path(__file__).with_name('audio-manual.md' if args.manual else 'audio-check.md'), stage / 'README.md')
        manifest = stage / MANIFEST
        manifest.unlink()

        payload = sorted(file.relative_to(stage).as_posix() for file in stage.rglob('*')
                         if file.is_file())
        expected = {name: digest(stage / name) for name in payload}
        manifest.write_text(''.join(f'{sha}  {name}\n' for name, sha in expected.items()),
                            encoding='utf-8')
        archive = work / 'audio.zip'
        with ZipFile(archive, 'x', compression=ZIP_DEFLATED) as zipped:
            for name in [*payload, MANIFEST]:
                zipped.write(stage / name, arcname=name)
        verify(archive, expected, args.commit)
        with args.zip.open('xb') as output, archive.open('rb') as source:
            shutil.copyfileobj(source, output)

    print(f'Audio check ZIP {args.zip.name}')
    print(f'Audio check ZIP SHA-256 {digest(args.zip)}', flush=True)


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    for name in ('stage', 'toolchain', 'msys', 'objdump', 'font', 'font-license', 'launcher', 'zip'):
        parser.add_argument(f'--{name}', type=Path, required=True)
    parser.add_argument('--commit', required=True)
    parser.add_argument('--manual', action='store_true')
    package(parser.parse_args())
