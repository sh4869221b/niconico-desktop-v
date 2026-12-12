"""Assemble the branch-only D3D11 verification ZIP from the hosted Windows build."""

from argparse import ArgumentParser
from hashlib import file_digest
import os
from pathlib import Path
import re
import shutil
import subprocess
from zipfile import ZIP_DEFLATED, ZipFile

from development import GUI_REVISION, UI_REVISION, V_REVISION, VGLYPH_REVISION
from webview2 import VERSION as WEBVIEW2_VERSION


# The pinned vlang/gui embeds this upstream file into both GUI executables.
FEATHERICON_SOURCE = 'https://github.com/feathericon/feathericon/blob/c60fd50debdce9fc6bfda37eda2d7c812e769d03/build/fonts/feathericon.ttf'
FEATHERICON_SHA = 'd232ac9f45d4116c532fae628993f48bd63df2317215e9332f049c59f39d87c7'


def digest(path):
    with path.open('rb') as stream:
        return file_digest(stream, 'sha256').hexdigest()


def imports(objdump, binary):
    result = subprocess.run([objdump, '-p', binary], check=True, capture_output=True, text=True)
    return re.findall(r'^\s*DLL Name:\s*(\S+)\s*$', result.stdout, re.M)


def copy_imports(stage, msys, objdump):
    system = Path(os.environ['SystemRoot']) / 'System32'
    runtime = {file.name.lower(): file for file in (msys / 'mingw64/bin').glob('*.dll')}
    pending = list(stage.glob('*.exe')) + list(stage.glob('*.dll'))
    seen = {file.name.lower() for file in pending}
    copied = set()
    for binary in pending:
        for name in imports(objdump, binary):
            key = name.lower()
            if key in seen or key.startswith(('api-ms-win-', 'ext-ms-win-')):
                continue
            seen.add(key)
            if (system / name).is_file():
                continue
            if key not in runtime:
                raise ValueError(f'Missing runtime dependency {name} imported by {binary.name}')
            path = shutil.copy2(runtime[key], stage / runtime[key].name)
            pending.append(Path(path))
            copied.add(f'mingw64/bin/{runtime[key].name}')
    return copied


def fields(path):
    result = {}
    for entry in path.read_text(encoding='utf-8').strip().split('\n\n'):
        if not entry.strip():
            continue
        name, *values = entry.splitlines()
        result[name.strip('%')] = values
    return result


def record_runtime(msys, stage, libraries):
    sources = []
    pending = set(libraries)
    for files in sorted((msys / 'var/lib/pacman/local').glob('*/files')):
        owned = set(fields(files).get('FILES', []))
        used = owned & pending
        if not used:
            continue
        metadata = fields(files.with_name('desc'))
        name, = metadata['NAME']
        version, = metadata['VERSION']
        base, = metadata.get('BASE', [name.replace('mingw-w64-x86_64-', 'mingw-w64-', 1)])
        source = f'https://repo.msys2.org/mingw/sources/{base}-{version.split(":")[-1]}.src.tar.zst'
        sources.extend([f'{name} {version}', f'  License: {", ".join(metadata.get("LICENSE", []))}',
                        f'  DLLs: {", ".join(sorted(Path(file).name for file in used))}',
                        f'  Package: https://packages.msys2.org/packages/{name}',
                        f'  Source: {source}', ''])
        for file in sorted(owned):
            if file.startswith('mingw64/share/licenses/') and (msys / file).is_file():
                relative = Path(file).relative_to('mingw64/share/licenses')
                dest = stage / 'licenses' / 'MSYS2' / relative
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(msys / file, dest)
        pending -= used
    if pending:
        raise ValueError(f'No installed MSYS2 package owns {sorted(pending)}')
    (stage / 'RUNTIME-SOURCES.txt').write_text('\n'.join(sources), encoding='utf-8')


def package(args):
    if digest(args.toolchain / 'modules/gui/assets/feathericon.ttf') != FEATHERICON_SHA:
        raise ValueError('Verify the upstream Feathericon font and notice before packaging')
    stage = args.stage
    licenses = stage / 'licenses'
    licenses.mkdir()
    shutil.copy2(args.font, stage)
    shutil.copy2(args.font_license, licenses / 'Noto-OFL.txt')
    shutil.copy2(args.launcher / 'Feathericon-MIT.txt', licenses / 'Feathericon-MIT.txt')
    assets = {
        'V.txt': 'distribution/v/LICENSE',
        'Mbed-TLS.txt': 'distribution/v/thirdparty/mbedtls/LICENSE',
        'vlang-ui.txt': 'modules/ui/LICENSE',
        'vlang-gui.txt': 'modules/gui/LICENSE',
        'vglyph-README.md': 'modules/vglyph/README.md',
        'vglyph-v.mod': 'modules/vglyph/v.mod',
    }
    for name, source in assets.items():
        shutil.copy2(args.toolchain / source, licenses / name)
    for file in ('WebView2-LICENSE.txt', 'WebView2-NOTICE.txt'):
        (stage / file).rename(licenses / file)
    if args.login_qa:
        shutil.copy2(args.launcher / 'fonts.conf', stage)
        shutil.copy2(Path(__file__).resolve().parents[2] / 'docs/windows-login-qa.md', stage / 'README.md')
    else:
        for name in ('Run-GUI.cmd', 'Run-Isolated.cmd', 'Run-Local.cmd', 'Run-Visitor.cmd', 'fonts.conf', 'README.md'):
            shutil.copy2(args.launcher / name, stage)
    runtime = copy_imports(stage, args.msys, args.objdump)
    record_runtime(args.msys, stage, runtime)
    (stage / 'BUILD.txt').write_text(
        f'Source {args.commit}\n'
        f'V 0.5.3 {V_REVISION}\n'
        f'vlang/ui {UI_REVISION}\n'
        f'vlang/gui {GUI_REVISION}\n'
        f'vglyph {VGLYPH_REVISION}\n'
        f'Feathericon {FEATHERICON_SOURCE}\n'
        f'Feathericon SHA-256 {FEATHERICON_SHA} (licenses/Feathericon-MIT.txt)\n'
        f'Microsoft.Web.WebView2 {WEBVIEW2_VERSION} (x64 loader)\n'
        + ('Windows x64 D3D11, Media Foundation, official WebView2 (Login QA only)\n'
           'Start-LoginQA.exe -> NiconicoDesktopV-LoginQA.exe\n' if args.login_qa else
        'Windows x64 D3D11, Media Foundation, official WebView2 (normal GUI only)\n'
        'Run-Visitor.cmd -> Start-Visitor.exe -> NiconicoDesktopV-Visitor.exe (no login or library)\n'),
        encoding='utf-8')
    payload = sorted(file for file in stage.rglob('*') if file.is_file())
    manifest = stage / 'SHA256SUMS.txt'
    manifest.write_text(''.join(f'{digest(file)}  {file.relative_to(stage).as_posix()}\n'
                                for file in payload), encoding='utf-8')
    with ZipFile(args.zip, 'x', compression=ZIP_DEFLATED) as archive:
        for file in [*payload, manifest]:
            archive.write(file, arcname=file.relative_to(stage).as_posix())
    print(f'GUI ZIP {args.zip.name}')
    print(f'GUI ZIP SHA-256 {digest(args.zip)}', flush=True)


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    for name in ('stage', 'toolchain', 'msys', 'objdump', 'font', 'font-license', 'launcher', 'zip'):
        parser.add_argument(f'--{name}', type=Path, required=True)
    parser.add_argument('--login-qa', action='store_true')
    parser.add_argument('--commit', required=True)
    package(parser.parse_args())
