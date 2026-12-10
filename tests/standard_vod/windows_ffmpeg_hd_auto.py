"""Run a Boehm GUI synthetic HD trial without desktop input automation."""

from argparse import ArgumentParser
from contextlib import contextmanager
import ctypes as c
from ctypes import wintypes as w
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import time

from ffmpeg_gui_media import media
from windows_ffmpeg_hd_manual import MODES, RATE, player_trace, report, verify_source


class BasicLimits(c.Structure):
    _fields_ = [('times', c.c_int64 * 2), ('flags', w.DWORD),
                ('working_set', c.c_size_t * 2), ('process_limit', w.DWORD),
                ('affinity', c.c_size_t), ('priority', w.DWORD), ('scheduling', w.DWORD)]


class ExtendedLimits(c.Structure):
    _fields_ = [('basic', BasicLimits), ('io', c.c_uint64 * 6), ('memory', c.c_size_t * 4)]


class Accounting(c.Structure):
    _fields_ = [('times', c.c_int64 * 4), ('faults', w.DWORD), ('total', w.DWORD),
                ('active', w.DWORD), ('terminated', w.DWORD)]


@contextmanager
def owned_catalog(command, cwd, env):
    import _winapi

    kernel = c.WinDLL('kernel32', use_last_error=True)
    api = (
        ('CreateJobObjectW', [c.c_void_p, w.LPCWSTR], w.HANDLE),
        ('SetInformationJobObject', [w.HANDLE, c.c_int, c.c_void_p, w.DWORD], w.BOOL),
        ('AssignProcessToJobObject', [w.HANDLE, w.HANDLE], w.BOOL),
        ('QueryInformationJobObject', [w.HANDLE, c.c_int, c.c_void_p, w.DWORD, c.c_void_p], w.BOOL),
        ('ResumeThread', [w.HANDLE], w.DWORD),
    )
    for name, args, result in api:
        proc = getattr(kernel, name)
        proc.argtypes = args
        proc.restype = result
    job = kernel.CreateJobObjectW(None, None)
    if not job:
        raise c.WinError(c.get_last_error())
    process = thread = None
    attached = False
    try:
        limits = ExtendedLimits()
        limits.basic.flags = 0x2000  # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if not kernel.SetInformationJobObject(job, 9, c.byref(limits), c.sizeof(limits)):
            raise c.WinError(c.get_last_error())
        process, thread, _, _ = _winapi.CreateProcess(
            str(command[0]), subprocess.list2cmdline([str(arg) for arg in command]),
            None, None, False, 0x404, env, str(cwd), subprocess.STARTUPINFO())
        if not kernel.AssignProcessToJobObject(job, int(process)):
            raise c.WinError(c.get_last_error())
        attached = True
        if kernel.ResumeThread(int(thread)) != 1:
            raise c.WinError(c.get_last_error())
        _winapi.CloseHandle(thread)
        thread = None

        def verify_exit():
            nonlocal process
            if _winapi.GetExitCodeProcess(process):
                raise ValueError('The catalog exited with an error.')
            _winapi.CloseHandle(process)
            process = None
            stats = Accounting()
            deadline = time.monotonic() + 2
            while True:
                if not kernel.QueryInformationJobObject(job, 1, c.byref(stats), c.sizeof(stats), None):
                    raise c.WinError(c.get_last_error())
                if not stats.active:
                    print(f'owned_job_processes={stats.total} active_after_exit=0', flush=True)
                    return
                if time.monotonic() >= deadline:
                    raise ValueError(f'Owned job still has {stats.active} active processes.')
                time.sleep(.025)

        yield lambda: _winapi.WaitForSingleObject(process, 0) == 0, verify_exit
    finally:
        if process is not None and not attached:
            _winapi.TerminateProcess(process, 1)
        _winapi.CloseHandle(job)
        if thread is not None:
            _winapi.CloseHandle(thread)
        if process is not None:
            _winapi.WaitForSingleObject(process, 2000)
            _winapi.CloseHandle(process)


def run(args):
    from windows_watch_gui import upstream

    args.work.mkdir()
    root = args.fixture
    if root is None:
        root = args.work / 'media'
        root.mkdir()
        files = media(args.ffmpeg, root, *MODES[args.resolution], RATE)
    else:
        files = {path.name: path.read_bytes() for path in sorted(root.iterdir()) if path.is_file()}
    total = verify_source(args.ffmpeg, root, MODES[args.resolution])
    digest = sha256()
    for name, data in sorted(files.items()):
        digest.update(name.encode('ascii') + b'\0' + sha256(data).digest())
    print(f'input={args.resolution}/{RATE} decoded_source_frames={total} '
          f'fixture_inventory_sha256={digest.hexdigest()} texture=640x360', flush=True)

    env = dict(os.environ)
    for key in ('LOCALAPPDATA', 'APPDATA', 'USERPROFILE', 'XDG_CACHE_HOME'):
        path = args.work / key.lower()
        path.mkdir()
        env[key] = str(path)
    for key in ('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NICO_WATCH_SYNTHETIC_SESSION', 'FFREPORT',
                'NICO_GUI_HD_GPU', 'NICO_GUI_HD_PCI'):
        env.pop(key, None)
    profile = args.work / 'niconico-desktop-v-fixture'
    profile.mkdir()
    catalog = args.work / 'catalog.trace'
    player = args.work / 'player.trace'
    env.update(NICONICO_UI_FONT=str(args.font), NICONICO_FIXTURE_LIBRARY_DIR=str(args.work),
               NICO_WATCH_UI_TRACE=str(catalog), NICO_GUI_WATCH_TRACE=str(player),
               NICO_GUI_HD_AUTOPLAY='1', NO_PROXY='127.0.0.1,localhost')
    engine = 'software'
    selection = ''
    if args.adapter is not None:
        from windows_d3d11va import adapters, select_adapter
        device = select_adapter(adapters(), args.adapter)
        engine = 'd3d11va'
        pci = f'{device.vendor:04x}:{device.device:04x}'
        selection = f'{device.ordinal}/{pci}'
        print(f'gpu_requested={device.ordinal} PCI={pci} LUID={device.luid:016x}', flush=True)
    if args.expect_unavailable_adapter:
        engine = 'd3d11va'
        selection = '31/ffff:ffff'
    (profile / 'playback.json').write_text(json.dumps(
        {'ffmpeg': True, 'ffmpeg_path': str(args.ffmpeg), 'ffmpeg_gpu_adapter': selection}), encoding='utf-8')
    first = last = None
    with upstream(files, catalog=True) as (port, _, pairs):
        command = [args.app, '--watch-ui-fixture', str(port), '--gui-stream']
        with owned_catalog(command, args.work, env) as (exited, verify_exit):
            deadline = time.monotonic() + 65
            while True:
                rows = player_trace(player)
                now = time.monotonic()
                if first is None and any(row[:1] == ['ffmpeg-frame'] for row in rows):
                    first = now
                if last is None and ['hd-child', 'eos'] in rows:
                    last = now
                if exited():
                    verify_exit()
                    break
                if now >= deadline:
                    raise ValueError('Owned GUI tree exceeded its playback deadline.')
                time.sleep(.1)
    rows = player_trace(player)
    if (len(pairs) != 1 or ['hd-catalog', 'closed', '0'] not in player_trace(catalog)
            or ['service-backend', 'ffmpeg', engine, 'waveout'] not in rows):
        raise ValueError('The isolated FFmpeg watch process did not open and exit as expected.')
    if args.expect_unavailable_adapter:
        if (['hd-child', 'failed'] not in rows or ['hd-d3d11va', 'verified', 'cpu-readback'] in rows
                or not any(row[:1] == ['mf-state'] and '一意に確認できません' in ' '.join(row) for row in rows)):
            raise ValueError('Unavailable saved GPU identity did not fail closed.')
        print('Saved GPU identity refused; no CPU fallback and all owned children exited.')
        return
    if ['hd-child', 'eos'] not in rows:
        no_endpoint = any(row[:1] == ['mf-state'] and 'WaveOut 2' in ' '.join(row) for row in rows)
        if args.hosted_no_endpoint and no_endpoint and ['hd-child', 'failed'] in rows:
            print('Hosted WaveOut 2 surfaced; FFmpeg GUI and job cleanup verified. No playback result.')
            return
        raise ValueError(f'{engine} playback failed to reach EOS; inspect the isolated player trace.')
    if engine == 'd3d11va':
        if ['hd-d3d11va', 'verified', 'cpu-readback'] not in rows:
            raise ValueError('The GUI did not verify D3D11VA surfaces on the selected device.')
        print('gpu_verified=d3d11va cpu_readback=true software_fallback=false')
    report(rows, total, last - first if first is not None and last is not None else None)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('resolution', choices=MODES)
    for key in ('app', 'font', 'ffmpeg', 'work'):
        parser.add_argument(key, type=lambda value: Path(value).resolve())
    parser.add_argument('--fixture', type=lambda value: Path(value).resolve())
    parser.add_argument('--hosted-no-endpoint', action='store_true',
                        help='CI only: allow explicit WaveOut 2 after proving clean child shutdown')
    engine = parser.add_mutually_exclusive_group()
    engine.add_argument('--adapter', type=int, choices=range(32), metavar='DXGI_ORDINAL')
    engine.add_argument('--expect-unavailable-adapter', action='store_true')
    args = parser.parse_args()
    if os.name != 'nt' or c.sizeof(c.c_void_p) != 8:
        parser.exit(2, 'Run this probe in 64-bit Python on Windows.\n')
    try:
        run(args)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        parser.exit(1, f'{exc}\n')


if __name__ == '__main__':
    main()
