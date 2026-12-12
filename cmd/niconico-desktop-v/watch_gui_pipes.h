#ifndef NICONICO_WATCH_GUI_PIPES_H
#define NICONICO_WATCH_GUI_PIPES_H

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <wchar.h>
#include <windows.h>

typedef struct NicoGuiProcess {
    HANDLE process;
    HANDLE input;
    HANDLE output;
} NicoGuiProcess;

static void nico_gui_close_pipe(void *pipe) {
    if (pipe) CloseHandle(pipe);
}

static int nico_gui_read_pipe(HANDLE pipe, void *buffer, DWORD capacity) {
    DWORD available = 0;
    if (!PeekNamedPipe(pipe, NULL, 0, NULL, &available, NULL)) return -1;
    if (available == 0) return 0;
    DWORD received = 0;
    DWORD limit = available < capacity ? available : capacity;
    if (!ReadFile(pipe, buffer, limit, &received, NULL) || received == 0) return -1;
    return (int)received;
}

static DWORD nico_gui_write_pipe(HANDLE pipe, const void *buffer, DWORD length) {
    DWORD written = 0;
    if (!WriteFile(pipe, buffer, length, &written, NULL)) return GetLastError();
    return written == length ? 0 : ERROR_WRITE_FAULT;
}

static void *nico_gui_pipe_from_handle(uint64_t value) {
    HANDLE pipe = (HANDLE)(uintptr_t)value;
    return GetFileType(pipe) == FILE_TYPE_PIPE ? pipe : NULL;
}

static void *nico_gui_start_process(const wchar_t *exe, uint32_t *pid, uint32_t *error) {
    NicoGuiProcess *player = calloc(1, sizeof *player);
    HANDLE pipes[2] = {0};
    PROCESS_INFORMATION info = {0};
    SECURITY_ATTRIBUTES security = {sizeof security, NULL, TRUE};
    STARTUPINFOEXW startup = {0};
    SIZE_T attribute_bytes = 0;
    bool initialized = false;
    wchar_t *command = NULL;

    *error = ERROR_NOT_ENOUGH_MEMORY;
    if (!player) return NULL;
    if (!CreatePipe(&pipes[0], &player->input, &security, 65536) ||
        !CreatePipe(&player->output, &pipes[1], &security, 65536) ||
        !SetHandleInformation(player->input, HANDLE_FLAG_INHERIT, 0) ||
        !SetHandleInformation(player->output, HANDLE_FLAG_INHERIT, 0)) {
        *error = GetLastError();
        goto cleanup;
    }
    InitializeProcThreadAttributeList(NULL, 1, 0, &attribute_bytes);
    startup.lpAttributeList = malloc(attribute_bytes);
    if (!startup.lpAttributeList) goto cleanup;
    if (!InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &attribute_bytes)) {
        *error = GetLastError();
        goto cleanup;
    }
    initialized = true;
    if (!UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
            pipes, sizeof pipes, NULL, NULL)) {
        *error = GetLastError();
        goto cleanup;
    }
    size_t path_length = wcslen(exe);
    if (path_length > 32000) {
        *error = ERROR_FILENAME_EXCED_RANGE;
        goto cleanup;
    }
    size_t capacity = path_length + 90;
    command = malloc(capacity * sizeof *command);
    if (!command) goto cleanup;
    int length = _snwprintf(command, capacity, L"\"%ls\" --gui-watch-child %llu %llu", exe,
        (unsigned long long)(uintptr_t)pipes[0], (unsigned long long)(uintptr_t)pipes[1]);
    if (length < 0 || (size_t)length >= capacity) {
        *error = ERROR_INVALID_PARAMETER;
        goto cleanup;
    }
    startup.StartupInfo.cb = sizeof startup;
    if (!CreateProcessW(exe, command, NULL, NULL, TRUE, EXTENDED_STARTUPINFO_PRESENT,
            NULL, NULL, &startup.StartupInfo, &info)) {
        *error = GetLastError();
        goto cleanup;
    }
    CloseHandle(info.hThread);
    player->process = info.hProcess;
    *pid = info.dwProcessId;
    *error = 0;

cleanup:
    nico_gui_close_pipe(pipes[0]);
    nico_gui_close_pipe(pipes[1]);
    if (initialized) DeleteProcThreadAttributeList(startup.lpAttributeList);
    free(startup.lpAttributeList);
    free(command);
    if (!player->process) {
        nico_gui_close_pipe(player->input);
        nico_gui_close_pipe(player->output);
        free(player);
        return NULL;
    }
    return player;
}

static bool nico_gui_process_alive(NicoGuiProcess *player) {
    return WaitForSingleObject(player->process, 0) == WAIT_TIMEOUT;
}

static int nico_gui_process_read(NicoGuiProcess *player, void *buffer, DWORD size) {
    return nico_gui_read_pipe(player->output, buffer, size);
}

static DWORD nico_gui_process_write(NicoGuiProcess *player, const void *buffer, DWORD size) {
    return nico_gui_write_pipe(player->input, buffer, size);
}

static DWORD nico_gui_process_close(NicoGuiProcess *player) {
    // EOF requests a normal shutdown. Only this catalog-owned process may be
    // terminated, and only if it remains alive after a short grace period.
    DWORD code = ERROR_PROCESS_ABORTED;
    nico_gui_close_pipe(player->input);
    if (WaitForSingleObject(player->process, 200) == WAIT_TIMEOUT) {
        TerminateProcess(player->process, ERROR_PROCESS_ABORTED);
        WaitForSingleObject(player->process, 200);
    }
    GetExitCodeProcess(player->process, &code);
    nico_gui_close_pipe(player->output);
    CloseHandle(player->process);
    free(player);
    return code;
}
#endif
