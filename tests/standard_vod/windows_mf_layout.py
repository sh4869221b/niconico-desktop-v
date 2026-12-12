"""GitHub Windows VM only, no GUI, account, login, library, or preexisting store."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import stat
import subprocess
import sys
from threading import Thread

from windows_watch_gui import media


def metadata(folder):
    # Only fresh synthetic paths. Inspect attributes, never the target.
    remaining = [folder]
    hits = []
    while remaining:
        item = remaining.pop()
        info = item.stat(follow_symlinks=False)
        if info.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
            hits.append((item.relative_to(folder).as_posix().lower(), info.st_reparse_tag))
        elif stat.S_ISDIR(info.st_mode):
            remaining.extend(item.iterdir())
    known = ('appdata/local/microsoft/windows/inetcache/content.ie5', 0xa0000003)
    print(f'Native reparse={len(hits)} content_ie5={hits.count(known)}', flush=True)
    return hits == [known], len(hits)


def main():
    if not (__debug__ and os.name == 'nt' and os.getenv('GITHUB_ACTIONS') == 'true'
            and os.getenv('RUNNER_ENVIRONMENT') == 'github-hosted'):
        raise SystemExit('Requires an ephemeral GitHub-hosted Windows runner')
    encoder, program = map(Path, sys.argv[1:])
    root = Path(os.environ['RUNNER_TEMP']) / 'mf-layout-control'
    root.mkdir()
    inputs = root / 'generated'
    inputs.mkdir()
    files = media(encoder, inputs)
    subprocess.run([encoder, '-nostdin', '-v', 'error', '-i', 'video.m3u8', '-i', 'audio.m3u8',
                    '-c', 'copy', 'ordinary.mp4'], check=True, cwd=inputs)
    mp4 = (inputs / 'ordinary.mp4').read_bytes()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            key = self.path[1:]
            if key not in files:
                return self.send_error(404)
            data = files[key]
            self.send_response(200)
            self.send_header('Content-Type', 'application/vnd.apple.mpegurl'
                             if key.endswith('.m3u8') else 'video/mp4')
            self.send_header('Content-Length', str(len(data)))
            self.end_headers()
            if self.command == 'GET':
                self.wfile.write(data)

        do_HEAD = do_GET

    results = {}
    with ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            for mode in ['bytes', 'hls', 'hls-separate', 'bytes-separate']:
                print('Native mode=' + mode, flush=True)
                store = root / mode
                store.mkdir()
                env = {k: os.environ[k] for k in ('SystemDrive', 'SystemRoot', 'WINDIR')}
                env['PATH'] = str(Path(env['SystemRoot']) / 'System32')
                for key in ('APPDATA', 'HOME', 'LOCALAPPDATA', 'TEMP', 'TMP', 'TMPDIR',
                            'USERPROFILE', 'XDG_CACHE_HOME', 'XDG_CONFIG_HOME',
                            'XDG_DATA_HOME', 'XDG_STATE_HOME'):
                    env[key] = str(store)
                if mode.endswith('-separate'):
                    scratch = root / (mode + '-scratch')
                    scratch.mkdir()
                    env['USERPROFILE'] = str(scratch)
                local = mode.startswith('bytes')
                subprocess.run([program, 'bytes' if local else str(server.server_port)],
                               input=mp4 if local else b'', cwd=inputs, env=env, check=True, timeout=35)
                print('Native storage', flush=True)
                results[mode] = metadata(store)
                if mode.endswith('-separate'):
                    print('Native scratch', flush=True)
                    results[mode + '-scratch'] = metadata(scratch)
        finally:
            server.shutdown()
            thread.join()
    # Diagnostic only. All modes must have played with actual MF frame transfer.
    print('Native isolated control results', results, flush=True)


if __name__ == '__main__':
    main()
