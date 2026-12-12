"""Set up and use the pinned Linux/Windows x64 development compiler."""

from argparse import ArgumentParser, REMAINDER
from hashlib import file_digest, sha256
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
from urllib.request import urlopen

from prepare_v053_d3d11 import PATCHED_SHA, SHADER, prepare as prepare_windows
from webview2 import ensure as ensure_webview2


PROJECT = Path(__file__).resolve().parents[2]
VERSION = '0.5.3'
V_REVISION = 'c53fad065b549fcb50406f59aeea1b1c320541af'
UI_REVISION = '1042ba31b0d4b07eca0b221f58bcc5940a2307f8'
GUI_REVISION = '3893fbf085a687fe57c03f493675bb53ed7399d5'
VGLYPH_REVISION = '408aed5bb51be452f48e5bacc223dc86c2e9ed4b'
GUI_GG_SHA = 'c33107a93ddc193aef5eed42065a65bb2b496bcb3e9539c784a11052b4d653a5'
GUI_WINDOWS_SOKOL_SHA = '9bebcda76afdc8164d2603b7cc580ec64449fb33400c57e38800c570d2c6f280'
GUI_WINDOWS_INLINE = PROJECT / 'tools/toolchain/gui-windows-inline-ime.patch'
GUI_WINDOWS_INPUT = PROJECT / 'tools/toolchain/gui-windows-input.patch'
LINUX_ZIP_SHA = 'e4af4b5a14bba7c070e1a0fdf504b28e96ed9a040a7c6ffdbe7d4c9fed7501e7'
MODULE_PATH = f'{PROJECT / "modules"}|@vlib|@vmodules'
BUILD_FLAGS = ('-prod', '-cc', 'gcc', '-cflags', '-fno-lto')


def compiler_env(root):
    env = dict(os.environ)
    for name in ('VFLAGS', 'VCACHE', 'VMODULES', 'V3CACHE', 'VTMP'):
        env.pop(name, None)
    env.update(VMODULES=str(root / 'modules'), VCACHE=str(root / 'vcache'),
               V3CACHE=str(root / 'v3cache'), VTMP=str(root / 'tmp'))
    return env


def checked_compiler(root, env):
    windows = os.name == 'nt'
    binary = root / 'distribution' / 'v' / ('v.exe' if windows else 'v')
    version = subprocess.check_output([binary, 'version'], env=env, text=True).strip()
    if version.split() != ['V', VERSION, V_REVISION[:7]]:
        raise ValueError(f'Unexpected compiler: {version}')
    if windows:
        if sha256((root / 'distribution' / SHADER).read_bytes()).hexdigest() != PATCHED_SHA:
            raise ValueError('Unexpected installed Windows shader SHA-256')
    return binary, version


def checkout_module(root, name, revision):
    path = root / 'modules' / name
    path.mkdir(parents=True)
    git = ['git', '-C', str(path)]
    subprocess.run([*git, 'init', '--quiet'], check=True)
    subprocess.run([*git, 'config', 'core.autocrlf', 'false'], check=True)
    subprocess.run([*git, 'fetch', '--no-tags', '--depth=1',
                    f'https://github.com/vlang/{name}.git', revision], check=True)
    subprocess.run([*git, 'checkout', '--quiet', '--detach', 'FETCH_HEAD'], check=True)
    if subprocess.check_output([*git, 'rev-parse', 'HEAD'], text=True).strip() != revision:
        raise ValueError(f'Unexpected {name} revision')
    return git


def setup(root, archive, gui_player):
    windows = os.name == 'nt'
    if platform.system() not in ('Linux', 'Windows') or platform.machine().lower() not in ('amd64', 'x86_64'):
        raise ValueError('The pinned setup supports Linux x64 and Windows x64')
    if root.exists():
        raise ValueError(f'Setup destination already exists: {root}')
    root.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.setup-', dir=root.parent) as temp:
        work = Path(temp)
        stage = work / 'toolchain'
        stage.mkdir()
        if archive is None:
            filename = 'v_windows.zip' if windows else 'v_linux.zip'
            archive = work / filename
            with urlopen(f'https://github.com/vlang/v/releases/download/{VERSION}/{filename}', timeout=60) as response:
                with archive.open('wb') as output:
                    shutil.copyfileobj(response, output)
        distribution = stage / 'distribution'
        if windows:
            prepare_windows(archive, distribution)
        else:
            with archive.open('rb') as source:
                if file_digest(source, 'sha256').hexdigest() != LINUX_ZIP_SHA:
                    raise ValueError('Unexpected Linux V ZIP SHA-256')
            subprocess.run(['unzip', '-q', archive, '-d', distribution], check=True)

        git = checkout_module(stage, 'ui', UI_REVISION)
        subprocess.run([*git, 'apply', PROJECT / 'tools/toolchain/ui-v053-compat.patch'], check=True)
        if gui_player:
            subprocess.run(['git', '-c', 'core.autocrlf=false', '-C', str(distribution / 'v'), 'apply',
                            PROJECT / 'tools/toolchain/gg-v053-sokol-event.patch'], check=True)
            if windows:
                subprocess.run(['git', '-c', 'core.autocrlf=false', '-C', str(distribution / 'v'),
                                'apply', PROJECT / 'tools/toolchain/sokol-windows-ime.patch'], check=True)
            git = checkout_module(stage, 'gui', GUI_REVISION)
            checkout_module(stage, 'vglyph', VGLYPH_REVISION)
            subprocess.run([*git, 'apply', PROJECT / 'tools/toolchain/gui-v053-compat.patch'],
                           check=True)
            subprocess.run([*git, 'apply', PROJECT / 'tools/toolchain/gui-streaming-image.patch'],
                           check=True)
            subprocess.run([*git, 'apply', GUI_WINDOWS_INPUT], check=True)
            if windows:
                subprocess.run([*git, 'apply', GUI_WINDOWS_INLINE], check=True)
        for name in ('vcache', 'v3cache', 'tmp'):
            (stage / name).mkdir()
        _, version = checked_compiler(stage, compiler_env(stage))
        stage.rename(root)
    print(f'{version}, official UI {UI_REVISION} with compatibility patch')
    if gui_player:
        print(f'Experimental player: official GUI {GUI_REVISION}, vglyph {VGLYPH_REVISION}')
    print(f'Development toolchain ready at {root}')


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=PROJECT / '.toolchain' / f'v{VERSION}')
    commands = parser.add_subparsers(dest='command', required=True)
    provision = commands.add_parser('setup', help='prepare a new isolated compiler and official UI')
    provision.add_argument('--archive', type=Path, help='use an already downloaded official ZIP')
    provision.add_argument('--gui-player', action='store_true', help='also set up the pinned vlang/gui player')
    run = commands.add_parser('v', help='run the pinned compiler with the project module path')
    run.add_argument('flags', nargs=REMAINDER)
    build = commands.add_parser('build', help='build the native app')
    build.add_argument('--output', type=Path, required=True)
    build.add_argument('--d3d11', action='store_true', help='explicitly select Windows D3D11')
    build.add_argument('--gui-player', action='store_true', help='use vlang/gui for local playback')
    build.add_argument('--visitor', action='store_true', help='build the Windows guest-only GUI and bootstrap')
    build.add_argument('flags', nargs=REMAINDER)
    args = parser.parse_args()
    root = args.root.resolve()
    if args.command == 'setup':
        setup(root, args.archive, args.gui_player)
        return 0
    if not root.is_dir():
        parser.error(f'Run setup first for {root}')
    env = compiler_env(root)
    binary, version = checked_compiler(root, env)
    flags = args.flags[1:] if args.flags[:1] == ['--'] else args.flags
    if args.command == 'build':
        if args.d3d11 and os.name != 'nt':
            parser.error('--d3d11 is for Windows builds')
        output = args.output.resolve()
        if args.visitor and (not args.gui_player or not args.d3d11
                             or output.name != 'NiconicoDesktopV-Visitor.exe'
                             or 'official_signin' in flags):
            parser.error('Use --gui-player --d3d11 --output <folder>/NiconicoDesktopV-Visitor.exe without sign-in')
        output.parent.mkdir(parents=True, exist_ok=True)
        backend = ('-d', 'sokol_d3d11') if args.d3d11 else ()
        gui_player = ('-d', 'gui_player') if args.gui_player else ()
        if args.gui_player:
            gg = root / 'distribution' / 'v' / 'vlib' / 'gg' / 'gg.c.v'
            if not (root / 'modules' / 'gui' / 'v.mod').is_file():
                parser.error('Prepare a fresh isolated root with setup --gui-player')
            actual_gg_sha = sha256(gg.read_text(encoding='utf-8').encode('utf-8')).hexdigest()
            if actual_gg_sha != GUI_GG_SHA:
                parser.error(f'Unexpected GUI gg source SHA-256 {actual_gg_sha}. '
                             'Prepare a fresh isolated root with setup --gui-player')
            if os.name == 'nt':
                sokol = root / 'distribution/v/thirdparty/sokol/sokol_app.h'
                if sha256(sokol.read_bytes()).hexdigest() != GUI_WINDOWS_SOKOL_SHA:
                    parser.error('Unexpected Windows GUI Sokol header. Prepare a fresh isolated '
                                 'root with setup --gui-player')
            if os.name == 'nt' and subprocess.run([
                    'git', '-C', root / 'modules/gui', 'apply', '--reverse', '--check',
                    GUI_WINDOWS_INPUT, GUI_WINDOWS_INLINE]).returncode:
                parser.error('Missing Windows GUI input patch. Prepare a fresh isolated root '
                             'with setup --gui-player')
        signin = ()
        if args.visitor:
            signin = ('-d', 'gui_visitor')
            launcher = output.with_name('Start-Visitor.exe')
            probe = ('-d', 'watch_ui_probe') if 'watch_ui_probe' in flags else ()
            subprocess.run([binary, '-path', MODULE_PATH, *BUILD_FLAGS, *probe, '-o', launcher,
                            PROJECT / 'cmd/gui-visitor'], check=True, env=env, cwd=PROJECT)
        elif os.name == 'nt':
            ensure_webview2(output.parent)
            if 'official_signin' not in flags:
                signin = ('-d', 'official_signin')
        flags = [*BUILD_FLAGS, *backend, *gui_player, *signin, *flags, '-o', output,
                 PROJECT / 'cmd/niconico-desktop-v']
        print(f'Building {output.name} with {version} ({"D3D11" if args.d3d11 else "default backend"})',
              flush=True)
    return subprocess.run([binary, '-path', MODULE_PATH, *flags], env=env, cwd=PROJECT).returncode


if __name__ == '__main__':
    raise SystemExit(main())
