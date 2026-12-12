"""Start an isolated Xvfb display and close a window through WM_DELETE_WINDOW."""

import ctypes as c
from contextlib import contextmanager
import os
import select
import subprocess


@contextmanager
def display(folder):
    # -displayfd allocates a free display, so concurrent runs cannot share UI input.
    read_fd, write_fd = os.pipe()
    with (folder / 'xvfb.log').open('wb') as log:
        try:
            server = subprocess.Popen(['Xvfb', '-displayfd', str(write_fd), '-screen', '0',
                                       '1280x800x24', '-nolisten', 'tcp', '-noreset'],
                                      pass_fds=(write_fd,), stdout=log, stderr=log)
        finally:
            os.close(write_fd)
        try:
            if not select.select([read_fd], [], [], 10)[0]:
                raise RuntimeError('Xvfb startup timed out')
            number = os.read(read_fd, 32).decode().strip()
            if not number.isdecimal():
                raise RuntimeError('Xvfb did not return a display number')
            yield ':' + number
        finally:
            os.close(read_fd)
            server.terminate()
            server.wait(timeout=10)


def close_window(name, window):
    # A bare Xvfb has no window manager. Deliver WM_DELETE_WINDOW ourselves.
    class Message(c.Structure):
        _fields_ = [('type', c.c_int), ('serial', c.c_ulong), ('send', c.c_int),
                    ('display', c.c_void_p), ('window', c.c_ulong), ('atom', c.c_ulong),
                    ('format', c.c_int), ('data', c.c_long * 5)]

    x = c.CDLL('libX11.so.6')
    x.XOpenDisplay.argtypes = [c.c_char_p]
    x.XOpenDisplay.restype = c.c_void_p
    x.XInternAtom.argtypes = [c.c_void_p, c.c_char_p, c.c_int]
    x.XInternAtom.restype = c.c_ulong
    x.XSendEvent.argtypes = [c.c_void_p, c.c_ulong, c.c_int, c.c_long, c.c_void_p]
    x.XCloseDisplay.argtypes = [c.c_void_p]
    connection = x.XOpenDisplay(name.encode())
    if not connection:
        raise RuntimeError('cannot connect to test X server')
    try:
        event = (c.c_long * 24)()
        msg = Message.from_buffer(event)
        msg.type, msg.window, msg.format = 33, int(window), 32
        msg.atom = x.XInternAtom(connection, b'WM_PROTOCOLS', 0)
        msg.data[0] = x.XInternAtom(connection, b'WM_DELETE_WINDOW', 0)
        if not x.XSendEvent(connection, msg.window, 0, 0, c.byref(event)):
            raise RuntimeError('could not send WM_DELETE_WINDOW')
    finally:
        x.XCloseDisplay(connection)
