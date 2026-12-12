"""Native desktop helpers for hosted Windows playback probes."""

import ctypes as c
from ctypes import wintypes as w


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
    """Allocate a bounded capture surface for the hosted Windows desktop."""

    def __init__(self, desktop, width=78, height=8):
        self.desktop = desktop
        self.dc = desktop.user.GetDC(None)
        self.mem = desktop.gdi.CreateCompatibleDC(self.dc) if self.dc else None
        self.bitmap = desktop.gdi.CreateCompatibleBitmap(self.dc, width, height) if self.mem else None
        self.original = desktop.gdi.SelectObject(self.mem, self.bitmap) if self.bitmap else None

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
