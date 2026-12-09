"""Drive the official Windows local VOD window on a disposable CI desktop."""

from argparse import ArgumentParser
from collections import Counter, defaultdict
import ctypes as c
from ctypes import wintypes as w
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import time

from endurance_fixture import PLAY_SECONDS, RATE, generate


class Desktop:
    def __init__(self):
        self.user = c.WinDLL('user32', use_last_error=True)
        self.gdi = c.WinDLL('gdi32', use_last_error=True)
        self.enum_callback = c.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)
        for dll, name, result, args in (
            (self.user, 'EnumWindows', w.BOOL, [self.enum_callback, w.LPARAM]),
            (self.user, 'IsWindowVisible', w.BOOL, [w.HWND]),
            (self.user, 'GetWindowThreadProcessId', w.DWORD, [w.HWND, c.POINTER(w.DWORD)]),
            (self.user, 'GetWindowTextW', c.c_int, [w.HWND, w.LPWSTR, c.c_int]),
            (self.user, 'SetForegroundWindow', w.BOOL, [w.HWND]),
            (self.user, 'GetForegroundWindow', w.HWND, []),
            (self.user, 'ClientToScreen', w.BOOL, [w.HWND, c.POINTER(w.POINT)]),
            (self.user, 'GetClientRect', w.BOOL, [w.HWND, c.POINTER(w.RECT)]),
            (self.user, 'GetDC', w.HDC, [w.HWND]),
            (self.user, 'ReleaseDC', c.c_int, [w.HWND, w.HDC]),
            (self.user, 'PostMessageW', w.BOOL, [w.HWND, w.UINT, w.WPARAM, w.LPARAM]),
            (self.gdi, 'CreateCompatibleDC', w.HDC, [w.HDC]),
            (self.gdi, 'CreateCompatibleBitmap', w.HBITMAP, [w.HDC, c.c_int, c.c_int]),
            (self.gdi, 'SelectObject', w.HANDLE, [w.HDC, w.HANDLE]),
            (self.gdi, 'DeleteObject', w.BOOL, [w.HANDLE]),
            (self.gdi, 'DeleteDC', w.BOOL, [w.HDC]),
            (self.gdi, 'BitBlt', w.BOOL, [w.HDC, c.c_int, c.c_int, c.c_int, c.c_int,
                                       w.HDC, c.c_int, c.c_int, w.DWORD]),
            (self.gdi, 'GetPixel', w.DWORD, [w.HDC, c.c_int, c.c_int]),
        ):
            call = getattr(dll, name)
            call.restype, call.argtypes = result, args
        self.user.SetProcessDPIAware()

    def window(self, process):
        found = []

        @self.enum_callback
        def add(hwnd, _):
            pid = w.DWORD()
            self.user.GetWindowThreadProcessId(hwnd, c.byref(pid))
            if pid.value == process.pid and self.user.IsWindowVisible(hwnd):
                title = c.create_unicode_buffer(120)
                self.user.GetWindowTextW(hwnd, title, len(title))
                if title.value.startswith('Niconico Desktop V'):
                    found.append(hwnd)
            return True

        self.user.EnumWindows(add, 0)
        return found[0] if found else None

    def post(self, hwnd, message, wparam=0, lparam=0):
        if not self.user.PostMessageW(hwnd, message, wparam, lparam):
            raise OSError(c.get_last_error(), f'PostMessageW {message:#x}')

    def click(self, hwnd, x, y):
        at = (y << 16) | x
        self.post(hwnd, 0x0200, 0, at)  # WM_MOUSEMOVE
        self.post(hwnd, 0x0201, 1, at)  # WM_LBUTTONDOWN
        self.post(hwnd, 0x0202, 0, at)  # WM_LBUTTONUP


class Screen:
    """Sample a 78x8 marker from the composed desktop, never the app texture."""

    def __init__(self, desktop, width=78, height=8):
        self.desktop = desktop
        self.width, self.height = width, height
        self.dc = desktop.user.GetDC(None)
        self.mem = desktop.gdi.CreateCompatibleDC(self.dc) if self.dc else None
        self.bitmap = desktop.gdi.CreateCompatibleBitmap(self.dc, width, height) if self.mem else None
        self.original = desktop.gdi.SelectObject(self.mem, self.bitmap) if self.bitmap else None
        self.counts = Counter()
        self.first_bad_strip = None

    def sample(self, hwnd):
        user, gdi = self.desktop.user, self.desktop.gdi
        if not self.original:
            self.counts['capture_unavailable'] += 1
            return None
        if user.GetForegroundWindow() != hwnd:
            self.counts['not_foreground'] += 1
            return None
        at = w.POINT(12, 4)
        if not user.ClientToScreen(hwnd, c.byref(at)):
            self.counts['position_unavailable'] += 1
            return None
        if not gdi.BitBlt(self.mem, 0, 0, 78, 8, self.dc, at.x, at.y, 0x00CC0020):
            self.counts['capture_unavailable'] += 1
            return None
        pixel = lambda i: gdi.GetPixel(self.mem, 3 + 6 * i, 4)
        if pixel(0) != 0xFF00FF or pixel(12) != 0xFF00FF:
            self.counts['anchors_absent'] += 1
            if self.first_bad_strip is None:
                self.first_bad_strip = [f'{pixel(i):06x}' for i in range(13)]
            return None
        bits = [pixel(i) for i in range(1, 12)]
        if any(value not in (0, 0xFFFFFF) for value in bits):
            self.counts['invalid_bits'] += 1
            return None
        self.counts['valid_marker'] += 1
        return sum(1 << bit for bit, value in enumerate(bits) if value)

    def video_colors(self, hwnd, number):
        user, gdi = self.desktop.user, self.desktop.gdi
        rect = w.RECT()
        at = w.POINT(0, 0)
        if (not self.original or user.GetForegroundWindow() != hwnd
                or not user.GetClientRect(hwnd, c.byref(rect))
                or not user.ClientToScreen(hwnd, c.byref(at))):
            return set()
        width, height = rect.right, rect.bottom
        if not (90 <= width <= self.width and 16 <= height <= self.height):
            return set()
        # Use one DWM snapshot for both the marker and the video. Repeated
        # screen GetPixel calls can span most of the short playback.
        if not gdi.BitBlt(self.mem, 0, 0, width, height, self.dc, at.x, at.y, 0x00CC0020):
            return set()
        marker = [gdi.GetPixel(self.mem, 15 + 6 * i, 8) for i in range(13)]
        if marker[0] != 0xFF00FF or marker[-1] != 0xFF00FF:
            return set()
        expected = [0xFFFFFF if number & (1 << bit) else 0 for bit in range(11)]
        if marker[1:-1] != expected:
            return set()
        colors = {gdi.GetPixel(self.mem, width * x // 16, height * y // 16)
                  for y in range(7, 11) for x in range(5, 12)}
        return colors - {0xFFFFFFFF}

    def client_palette(self, hwnd):
        # Read a few fixed pixels within the synthetic foreground player's client
        # area. Report counts, with no captured image or desktop artifact.
        user, gdi = self.desktop.user, self.desktop.gdi
        rect = w.RECT()
        at = w.POINT(0, 0)
        if (not self.dc or user.GetForegroundWindow() != hwnd
                or not user.GetClientRect(hwnd, c.byref(rect))
                or not user.ClientToScreen(hwnd, c.byref(at))):
            return None
        width, height = rect.right, rect.bottom
        colors = Counter(gdi.GetPixel(self.dc, at.x + width * x // 16, at.y + height * y // 16)
                         for y in range(4, 16) for x in range(2, 15))
        return {'client_dimensions': [width, height], 'distinct_colors': len(colors),
                'colors': [(f'{color:06x}', count) for color, count in colors.most_common(4)]}

    def close(self):
        gdi = self.desktop.gdi
        if self.original:
            gdi.SelectObject(self.mem, self.original)
        if self.bitmap:
            gdi.DeleteObject(self.bitmap)
        if self.mem:
            gdi.DeleteDC(self.mem)
        if self.dc:
            self.desktop.user.ReleaseDC(None, self.dc)


class Trace:
    def __init__(self, file):
        self.path = file
        self.offset = 0
        self.tail = b''
        self.events = defaultdict(list)

    def poll(self):
        try:
            with self.path.open('rb') as file:
                file.seek(self.offset)
                data = file.read()
                self.offset = file.tell()
        except (FileNotFoundError, PermissionError):
            return
        lines = (self.tail + data).split(b'\n')
        self.tail = lines.pop()
        for line in lines:
            name, *values = line.decode('utf-8').split()
            self.events[name].append(values)

    def last(self, name):
        events = self.events.get(name)
        return events[-1] if events else None


def wait(process, trace, condition, timeout):
    end = time.monotonic() + timeout
    while process.poll() is None and time.monotonic() < end:
        trace.poll()
        if result := condition():
            return result
        time.sleep(.015)
    return None


def summarize(trace, observed, fps, pause, resume, *, picture_count=None,
              selected_ids=(), report_ids=False):
    frames = [list(map(int, row)) for row in trace.events['commit']]
    duration = RATE // fps
    picture_count = PLAY_SECONDS * fps if picture_count is None else picture_count
    expected = set(range(1, picture_count + 1))
    pcm_frames = picture_count * duration
    committed = [number for number, *_ in frames]
    assert committed and committed == sorted(set(committed)) and set(committed) <= expected
    base = frames[0][1] - (frames[0][0] - 1) * duration
    assert all(at == base + (number - 1) * duration and end == at + duration
               and at <= read < end for number, at, end, read, _ in frames)
    assert trace.last('stage')[:2] == [str(pcm_frames)] * 2
    clocks = [list(map(int, row)) for row in trace.events['clock']]
    assert all(0 <= written - read <= 230400 and 0 <= pictures <= 12 for read, written, pictures, _ in clocks)
    lateness = [(read - at) / 48 for _, at, _, read, _ in frames]
    output = {
        'result': 'complete', 'fps': fps, 'media_seconds': picture_count / fps,
        'pcm_consumed_frames': pcm_frames,
        'canvas_committed_pictures': len(committed), 'missed_canvas_pictures': len(expected) - len(committed),
        'canvas_late_p95_ms': statistics.quantiles(lateness, n=100)[94] if len(lateness) > 1 else lateness[0],
        'canvas_late_max_ms': max(lateness),
        'max_sampled_ready_pictures': max(row[2] for row in clocks),
        'max_sampled_pcm_frames': max(row[1] - row[0] for row in clocks),
    }
    paused_ns = 0
    if pause is not None:
        paused = [read for read, _, _, ns in clocks if pause[2] + 50_000_000 <= ns < resume[2]]
        assert len(paused) >= 3 and max(paused) - min(paused) <= 1024, paused
        assert resume[0] == 1 and pause[0] == 0
        paused_ns = resume[2] - pause[2]
        output['paused_clock_span_frames'] = max(paused) - min(paused)
        output['pause_wall_seconds'] = paused_ns / 1e9
    first_motion = next(ns for read, _, _, ns in clocks if read > 0)
    output['active_wall_seconds'] = (int(trace.last('stage')[2]) - first_motion - paused_ns) / 1e9
    confirmed = [(number, (observed[number] - ns) / 1e6) for number, _, _, _, ns in frames
                 if number in observed and observed[number] >= ns]
    output['desktop_observed_pictures_lower_bound'] = len(confirmed)
    if report_ids:
        output['desktop_picture_ids'] = [number for number, _ in confirmed]
    if selected_ids:
        output.update(selected_pictures=len(selected_ids),
                      selected_canvas_pictures=len(set(committed).intersection(selected_ids)),
                      selected_desktop_lower_bound=sum(number in selected_ids for number, _ in confirmed))
    if len(confirmed) > 1:
        output['canvas_to_desktop_sample_p95_ms'] = statistics.quantiles(
            [delay for _, delay in confirmed], n=100)[94]
    return output


def play(desktop, app, font, master, folder, fps, software, *, capture_paused_palette=True,
         picture_count=None, exercise_pause=True, selected_ids=(), capture_screen=True,
         frame_trace=False, report_ids=False, settle_seconds=0, clock_compare=None):
    folder.mkdir()
    trace = Trace(folder / 'frames.tsv')
    env = dict(os.environ, NICONICO_UI_FONT=str(font), NICO_LOCAL_VOD_UI_TRACE=str(trace.path),
               NICO_LOCAL_VOD_UI_SOFTWARE_CLOCK='1' if software else '0')
    if frame_trace:
        env['NICO_LOCAL_VOD_FRAME_TRACE'] = '1'
    else:
        env.pop('NICO_LOCAL_VOD_FRAME_TRACE', None)
    if clock_compare is not None:
        env['NICO_LOCAL_VOD_CLOCK_COMPARE'] = clock_compare
    else:
        env.pop('NICO_LOCAL_VOD_CLOCK_COMPARE', None)
    screen = Screen(desktop) if capture_screen else None
    video_capture = Screen(desktop, 840, 610) if capture_screen and selected_ids else None
    hwnd = None
    result = {'fps': fps, 'clock': 'software-null' if software else 'WASAPI'}
    process = subprocess.Popen([app, '--local-split-vod'], env=env,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        hwnd = wait(process, trace, lambda: desktop.window(process), 12)
        ready = wait(process, trace, lambda: trace.last('ready'), 7) if hwnd else None
        if not ready:
            trace.poll()
            return dict(result, result='desktop-unavailable', exit_code=process.poll(),
                        trace_events=sorted(trace.events))
        if float(ready[-1]) != 1:
            return dict(result, result='desktop-scale-unverified', scale=ready[-1])
        desktop.user.SetForegroundWindow(hwnd)
        if settle_seconds:
            time.sleep(settle_seconds)
        if video_capture is not None:
            composed = wait(process, trace, lambda: screen.sample(hwnd) == 0, 5)
            if composed is None:
                return dict(result, result='composed-window-not-ready',
                            desktop_marker_samples=screen.counts, first_bad_strip=screen.first_bad_strip)
        field_x, field_y, open_x, open_y, pause_x, pause_y = map(int, ready[:-1])
        desktop.click(hwnd, field_x, field_y)
        for ch in str(master):
            desktop.post(hwnd, 0x0102, ord(ch), 1)  # WM_CHAR
        desktop.click(hwnd, open_x, open_y)
        opened = False
        audio_ready_at = None
        observed = {}
        pause = resume = None
        paused_palette = None
        selected_video_sample = None
        deadline = time.monotonic() + 65
        input_deadline = time.monotonic() + 6
        while process.poll() is None and time.monotonic() < deadline:
            number = screen.sample(hwnd) if screen is not None else None
            if number:
                observed.setdefault(number, time.perf_counter_ns())
                if video_capture is not None and selected_video_sample is None and number in selected_ids:
                    colors = video_capture.video_colors(hwnd, number)
                    if len(colors) >= 4:
                        selected_video_sample = {'picture_id': number, 'distinct_video_colors': len(colors)}
            trace.poll()
            now = time.monotonic()
            opened = bool(trace.last('opened'))
            if not opened and now >= input_deadline:
                return dict(result, result='window-input-unavailable')
            audio = trace.last('software_clock' if software else 'audio_api')
            if audio and audio_ready_at is None:
                if not software and audio[0] == '0':
                    return dict(result, result='audio-api-rejected', stage=trace.last('stage'))
                audio_ready_at = now
            reads = trace.last('clock')
            if audio_ready_at is not None and now - audio_ready_at >= 6 and int(reads[0]) == 0:
                return dict(result, result='audio-clock-stalled')
            if exercise_pause and not pause and reads and int(reads[0]) >= 8 * RATE:
                desktop.click(hwnd, pause_x, pause_y)
                ack = wait(process, trace, lambda: trace.last('control'), 3)
                assert ack and ack[0] == '0', ack
                pause = list(map(int, ack))
                if capture_paused_palette:
                    paused_palette = screen.client_palette(hwnd)
            elif pause and not resume and time.perf_counter_ns() - pause[2] >= 900_000_000:
                desktop.click(hwnd, pause_x, pause_y)
                ack = wait(process, trace, lambda: trace.last('control') if trace.last('control')[0] == '1'
                           else None, 3)
                assert ack, 'resume action did not reach UI'
                resume = list(map(int, ack))
            stage = trace.last('stage')
            if stage and stage[-1] == '再生完了':
                assert not exercise_pause or (pause and resume)
                summary = summarize(trace, observed, fps, pause, resume, picture_count=picture_count,
                                    selected_ids=selected_ids, report_ids=report_ids)
                if selected_ids:
                    summary['selected_video_sample'] = selected_video_sample
                return dict(result, **summary, desktop_marker_samples=screen.counts if screen is not None else None,
                            marker_ids_sampled=len(observed),
                            first_bad_strip=screen.first_bad_strip if screen is not None else None,
                            paused_client_palette=paused_palette)
            if stage and stage[-1].startswith('取得・復号エラー'):
                raise AssertionError(stage)
            time.sleep(.005)
        raise AssertionError(('playback did not reach EOF', trace.last('stage'), process.poll()))
    finally:
        if hwnd and process.poll() is None:
            desktop.post(hwnd, 0x0010)  # WM_CLOSE
            try:
                process.wait(timeout=6)
            except subprocess.TimeoutExpired:
                process.kill()
        if process.poll() is None:
            process.kill()
        process.wait(timeout=6)
        if screen is not None:
            screen.close()
        if video_capture is not None:
            video_capture.close()


def probe_window(desktop, app, font, folder):
    env = dict(os.environ, NICONICO_UI_FONT=str(font))
    for var in ('NICO_LOCAL_VOD_UI_TRACE', 'NICO_LOCAL_VOD_UI_SOFTWARE_CLOCK'):
        env.pop(var, None)
    process = subprocess.Popen([app, '--local-split-vod'], env=env,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    trace = Trace(folder / 'unused')
    try:
        hwnd = wait(process, trace, lambda: desktop.window(process), 12)
        if hwnd:
            desktop.post(hwnd, 0x0010)
            code = process.wait(timeout=6)
            return {'ordinary_window_found': True, 'exit_code': code}
        return {'ordinary_window_found': False, 'exit_code': process.poll()}
    finally:
        if process.poll() is None:
            process.kill()
            process.wait(timeout=6)


def graphics_capabilities():
    # Match the feature levels and flags requested by the official
    # Sokol D3D11 path. Null output interfaces request capability only.
    create = c.WinDLL('d3d11').D3D11CreateDevice
    create.argtypes = [c.c_void_p, c.c_uint, c.c_void_p, c.c_uint,
                       c.POINTER(c.c_uint), c.c_uint, c.c_uint, c.c_void_p,
                       c.POINTER(c.c_uint), c.c_void_p]
    create.restype = c.c_long
    levels = (c.c_uint * 2)(0xB100, 0xB000)
    observed = {}
    for name, driver in [('hardware', 1), ('warp', 5)]:
        level = c.c_uint()
        status = create(None, driver, None, 0x21, levels, len(levels), 7, None, c.byref(level), None)
        observed[name] = {'hresult': f'0x{status & 0xffffffff:08x}',
                          'feature_level': f'0x{level.value:04x}' if status >= 0 else None}
    return observed


def main():
    if sys.argv[1:] == ['--capabilities']:
        print(json.dumps({'d3d11': graphics_capabilities()}), flush=True)
        return
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('font', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    args.output.mkdir()
    desktop = Desktop()
    print(json.dumps(probe_window(desktop, args.app, args.font, args.output)), flush=True)
    for fps in (25, 30):
        fixture = args.output / f'fixture-{fps}'
        generate(fixture, fps)
        master = (fixture / 'master.m3u8').absolute()
        for software in (False, True):
            tag = f'{fps}-' + ('software' if software else 'wasapi')
            result = play(desktop, args.app, args.font, master, args.output / tag, fps, software)
            print(json.dumps(result, ensure_ascii=True), flush=True)
            if result['result'] not in ('audio-api-rejected', 'audio-clock-stalled') or software:
                break


if __name__ == '__main__':
    main()
