"""Extract, verify, and launch the same Windows GUI ZIP that CI uploads."""

from argparse import ArgumentParser
from hashlib import file_digest
import os
from pathlib import Path
import subprocess
import tempfile
import time
from types import SimpleNamespace
from zipfile import ZipFile

from windows_presentation import Desktop


def digest(path):
    with path.open('rb') as stream:
        return file_digest(stream, 'sha256').hexdigest()


def launch(folder, work):
    binary = folder / 'NiconicoDesktopV-GUI.exe'
    data = binary.read_bytes()
    for marker in (b'--watch-ui-fixture', b'--official-login-check', b'--synthetic-profile-write',
                   b'NICO_WATCH_UI_TRACE', b'NICO_MF_TEST_TRACE', b'NICO_GUI_WATCH_TRACE'):
        assert marker not in data, marker
    env = {key: value for key, value in os.environ.items()
           if not key.upper().startswith(('NICO_', 'NICONICO_', 'WEBVIEW2_'))}
    system = Path(os.environ['SystemRoot']) / 'System32'
    profile = work / 'isolated-profile'
    profile.mkdir()
    env.update(PATH=str(system), LOCALAPPDATA=str(profile), XDG_CACHE_HOME=str(profile / 'cache'),
               NICONICO_GUI_PACKAGE_FIXTURE='1', NICONICO_FIXTURE_LIBRARY_DIR=str(profile),
               FONTCONFIG_FILE=str(folder / 'fonts.conf'), FONTCONFIG_PATH=str(folder))
    desktop = Desktop()
    with (work / 'direct.log').open('wb') as log:
        direct = subprocess.Popen([binary, '--gui-stream', '--fixture'], cwd=folder, env=env,
                                  stdout=log, stderr=subprocess.STDOUT)
    try:
        deadline = time.monotonic() + 20
        while direct.poll() is None and time.monotonic() < deadline:
            hwnd = desktop.window(direct)
            if hwnd and (profile / 'niconico-desktop-v-fixture').is_dir():
                desktop.post(hwnd, 0x0010)
                assert direct.wait(timeout=8) == 0
                print('Direct GUI executable opened from the extracted ZIP')
                break
            time.sleep(.1)
        else:
            raise AssertionError(f'Extracted executable did not present a window. Exit {direct.poll()}')
    finally:
        if direct.poll() is None:
            direct.kill()
            direct.wait(timeout=8)
    env.pop('FONTCONFIG_FILE')
    env.pop('FONTCONFIG_PATH')
    for script in ('Run-GUI.cmd', 'Run-Isolated.cmd', 'Run-Local.cmd'):
        launch_script(folder, work, system, desktop, env.copy(), script)


def launch_script(folder, work, system, desktop, env, script):
    profile = work / script.removesuffix('.cmd')
    profile.mkdir()
    env.update(LOCALAPPDATA=str(profile), XDG_CACHE_HOME=str(profile / 'cache'))
    if script == 'Run-GUI.cmd':
        env.update(NICONICO_FIXTURE_LIBRARY_DIR=str(profile))
    else:
        env.pop('NICONICO_GUI_PACKAGE_FIXTURE')
        env.pop('NICONICO_FIXTURE_LIBRARY_DIR')
    local = script == 'Run-Local.cmd'
    command = '*--local-video' if local else '*--gui-stream --fixture'
    root = profile / 'NiconicoDesktopV-GUI-Trial' if script == 'Run-Isolated.cmd' else profile
    store = root / 'niconico-desktop-v-fixture'
    with (work / 'launch.log').open('wb') as log:
        process = subprocess.Popen([system / 'cmd.exe', '/d', '/c', script],
                                   cwd=folder, env=env, stdout=log, stderr=subprocess.STDOUT)
    try:
        ps = system / 'WindowsPowerShell/v1.0/powershell.exe'
        query = (f'Get-CimInstance Win32_Process -Filter "ParentProcessId = {process.pid}" | '
                 'Where-Object {$_.Name -eq "NiconicoDesktopV-GUI.exe" -and '
                 f'$_.CommandLine -like "{command}"}} | '
                 'Select-Object -ExpandProperty ProcessId')
        deadline = time.monotonic() + 25
        while process.poll() is None and time.monotonic() < deadline:
            probe = subprocess.check_output([ps, '-NoProfile', '-Command', query],
                                            env=env, text=True, timeout=8).strip()
            if probe.isdecimal():
                hwnd = desktop.window(SimpleNamespace(pid=int(probe)))
                if hwnd and (local or store.is_dir()):
                    desktop.post(hwnd, 0x0010)
                    assert process.wait(timeout=8) == 0
                    assert not (profile / 'NiconicoDesktopV-WebView2').exists()
                    assert not (profile / 'NiconicoDesktopV').exists()
                    if local:
                        assert not store.exists()
                    print(f'Extracted {script} opened and closed the D3D11 window with {command}')
                    return
            time.sleep(.2)
        raise AssertionError(f'Packaged GUI window did not appear. Launcher exit {process.poll()}')
    except (AssertionError, OSError, subprocess.SubprocessError):
        print((work / 'launch.log').read_text(encoding='utf-8', errors='replace'))
        raise
    finally:
        if process.poll() is None:
            subprocess.run([system / 'taskkill.exe', '/F', '/T', '/PID', str(process.pid)],
                           check=False, capture_output=True, timeout=8)
            process.wait(timeout=8)


def verify(archive, commit):
    with tempfile.TemporaryDirectory(prefix='nico-gui-zip-') as temp:
        work = Path(temp)
        folder = work / 'Extracted GUI'
        with ZipFile(archive) as zipped:
            assert zipped.testzip() is None
            zipped.extractall(folder)
        assert (folder / 'BUILD.txt').read_text(encoding='utf-8').splitlines()[0] == f'Source {commit}'
        entries = (folder / 'SHA256SUMS.txt').read_text(encoding='utf-8').splitlines()
        for line in entries:
            sha, name = line.split('  ', 1)
            assert digest(folder / name) == sha, name
        launch(folder, work)


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('zip', type=Path)
    parser.add_argument('commit')
    args = parser.parse_args()
    verify(args.zip, args.commit)
