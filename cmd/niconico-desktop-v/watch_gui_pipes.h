#ifndef NICONICO_WATCH_GUI_PIPES_H
#define NICONICO_WATCH_GUI_PIPES_H

#include <windows.h>

static int nico_gui_read_pipe(HANDLE pipe, void *buffer, DWORD capacity) {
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

static void *nico_gui_duplicate_standard_pipe(DWORD kind) {
    HANDLE pipe = GetStdHandle(kind);
    HANDLE copy = NULL;
    HANDLE process = GetCurrentProcess();
    if (GetFileType(pipe) != FILE_TYPE_PIPE) return NULL;
    if (!DuplicateHandle(process, pipe, process, &copy, 0, FALSE, DUPLICATE_SAME_ACCESS)) return NULL;
    return copy;
}

static DWORD nico_gui_write_pipe(HANDLE pipe, const void *buffer, DWORD length) {
    DWORD written = 0;
    if (!WriteFile(pipe, buffer, length, &written, NULL)) return GetLastError();
    return written == length ? 0 : ERROR_WRITE_FAULT;
}

#endif
