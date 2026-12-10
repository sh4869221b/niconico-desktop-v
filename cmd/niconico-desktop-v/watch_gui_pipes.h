#ifndef NICONICO_WATCH_GUI_PIPES_H
#define NICONICO_WATCH_GUI_PIPES_H

#include <windows.h>

static int nico_gui_read_stdin(void *buffer, DWORD capacity) {
    HANDLE pipe = GetStdHandle(STD_INPUT_HANDLE);
    DWORD available = 0;
    if (!PeekNamedPipe(pipe, NULL, 0, NULL, &available, NULL)) return -1;
    if (available == 0) return 0;
    DWORD received = 0;
    DWORD limit = available < capacity ? available : capacity;
    if (!ReadFile(pipe, buffer, limit, &received, NULL) || received == 0) return -1;
    return (int)received;
}

static void nico_gui_close_pipe(void *pipe) {
    CloseHandle(pipe);
}

static void nico_gui_write_stdout(const void *buffer, DWORD length) {
    DWORD written;
    WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), buffer, length, &written, NULL);
}

#endif
