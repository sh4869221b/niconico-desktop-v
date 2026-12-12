"""Bounded hosted-only observation of the first Visitor play in each fresh catalog."""
import _winapi
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import traceback

from windows_watch_stream_gui import exercise
from windows_watch_gui import media, upstream


def fault_event(pid, exe):
    # Only an Application Error for this job's binary and process. Never print
    # whole events, dump files, command lines or addresses from another app.
    query = r"""
    $events = Get-WinEvent -FilterHashtable @{LogName='Application'; ProviderName='Application Error';
      Id=1000; StartTime=(Get-Date).AddMinutes(-1)} -ErrorAction SilentlyContinue
    foreach ($event in $events) {
      $fields = @{}
      foreach ($item in ([xml]$event.ToXml()).Event.EventData.Data) { $fields[$item.Name] = $item.'#text' }
      if ($fields.AppPath -eq $env:NICO_TEST_EXE -and [long]$fields.ProcessId -eq [long]$env:NICO_TEST_PID) {
        [pscustomobject]@{module=$fields.ModuleName; code=$fields.ExceptionCode;
          offset=$fields.FaultingOffset} | ConvertTo-Json -Compress
        break
      }
    }
    """
    out = subprocess.run(['powershell.exe', '-NoProfile', '-NonInteractive', '-Command', query],
                         capture_output=True, text=True, timeout=10,
                         env=dict(os.environ, NICO_TEST_EXE=str(exe), NICO_TEST_PID=str(pid)))
    if not out.stdout.strip():
        return 'no matching event'
    event = json.loads(out.stdout)
    if event['module'] == exe.name and event['offset']:
        dump = subprocess.check_output([r'C:\mingw64\bin\objdump.exe', '-p', exe], text=True)
        base = next(line.split()[1] for line in dump.splitlines() if line.startswith('ImageBase'))
        address = int(base, 16) + int(event['offset'], 16)
        location = subprocess.check_output([r'C:\mingw64\bin\addr2line.exe', '-f', '-i', '-e',
                                            exe, hex(address)], text=True, timeout=15)
        event['location'] = location.strip().splitlines()[:10]
    return event


class Trial:
    def __init__(self, number):
        self.start = time.monotonic()
        self.launcher = None
        self.handles = {}
        self.info = dict(trial=number, utc=datetime.now(timezone.utc).isoformat(), sustained=number % 6 == 0)

    def observe(self, name, pid):
        # SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, test processes only.
        self.handles[name] = _winapi.OpenProcess(0x101000, False, pid)
        self.info[name] = pid
        self.info[name + '_ms'] = round((time.monotonic() - self.start) * 1000)

    def play(self, player, started, colors):
        self.info.update(first_check_s=started, colors=colors,
                         check_ms=round((time.monotonic() - self.start) * 1000))
        if self.info['sustained']:
            self.info['late_s'] = player.until(lambda: player.clock(
                lambda at, paused, seeking, ended: at >= 7.50 and not seeking and not paused))
            assert float(player.rows('mf-frame')[-1][1]) >= 7.0

    def finish(self, work, exe):
        codes = {'launcher': self.launcher.poll() if self.launcher else None}
        for name, handle in self.handles.items():
            try:
                _winapi.WaitForSingleObject(handle, 3000)
                codes[name] = _winapi.GetExitCodeProcess(handle)
            finally:
                _winapi.CloseHandle(handle)
        self.info['exits'] = codes
        for name in ('catalog', 'player'):
            path = work / (name + '.trace')
            lines = path.read_text(encoding='utf-8', errors='replace').splitlines() if path.exists() else []
            self.info[name + '_events'] = {tag: sum(row.startswith(tag + ' ') for row in lines)
                for tag in ('catalog-play', 'gui-child', 'gui-packet-accepted', 'service-comments',
                            'mf-frame', 'service-pipe-closed', 'gui-child-closed')
                if any(row.startswith(tag + ' ') for row in lines)}
        print(json.dumps(self.info), flush=True)
        for name in self.handles:
            if codes[name]:
                print('fault', name, fault_event(self.info[name], exe), flush=True)
        return codes == dict(launcher=0, catalog=0, player=0)


def main():
    assert os.environ.get('GITHUB_ACTIONS') == 'true' and os.environ.get('V_INPUT_TEST_HOST') == 'github-hosted'
    app, font, encoder, root = (Path(arg).resolve() for arg in sys.argv[1:])
    assert app.name == 'Start-Visitor.exe'
    generated = root / 'media'
    generated.mkdir(parents=True)
    files = media(encoder, generated)
    print('Fixture SHA-256', hashlib.sha256(b''.join(files[key] for key in sorted(files))).hexdigest())
    failures = []
    for number in range(1, 31):
        trial = Trial(number)
        work = root / str(number)
        work.mkdir()
        with upstream(files, catalog=True, long_comments=True, two_videos=True) as (port, requests, pairs):
            try:
                exercise(app, font, work, port, requests, pairs, visitor=True, startup=trial)
            except (AssertionError, OSError, subprocess.SubprocessError) as exc:
                trial.info['failure'] = [type(exc).__name__, *[f.lineno for f in traceback.extract_tb(exc.__traceback__)]]
            trial.info['grants'] = len(pairs)
            trial.info['segments'] = sum(item.endswith('.m4s') for item in requests)
            clean = trial.finish(work, app.with_name('NiconicoDesktopV-Visitor.exe'))
            if not clean or 'failure' in trial.info:
                failures.append(number)
        if len(failures) >= 3:
            break
    print('attempted', number, 'failures', failures, flush=True)
    assert not failures


if __name__ == '__main__':
    main()
