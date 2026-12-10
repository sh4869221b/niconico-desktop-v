/* Experimental FFmpeg process runner. Win32 pipes carry binary Matroska bytes. */
#ifndef NICO_FFMPEG_CHILD_H
#define NICO_FFMPEG_CHILD_H
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0601
#endif
#include <windows.h>
#include <objbase.h>

enum { NICO_FFMPEG_PIPE_CHUNK = 64 * 1024, NICO_FFMPEG_PIPE_EOF = -2 };

typedef struct {
    HANDLE process;
    HANDLE output;
    HANDLE job;
    HANDLE diagnostics;
    OVERLAPPED read;
    unsigned char *read_buffer;
    BOOL read_pending;
} NicoFfmpegChild;

static void nico_ffmpeg_close_handle(HANDLE handle) {
    if (handle && handle != INVALID_HANDLE_VALUE) CloseHandle(handle);
}

/* The parent owns the overlapped read side; only the synchronous writer is
 * inherited. Keep the buffer and OVERLAPPED alive through cancellation. */
static BOOL nico_ffmpeg_async_pipe(NicoFfmpegChild *child, HANDLE *writer,
        SECURITY_ATTRIBUTES *security) {
    GUID guid;
    wchar_t id[39];
    wchar_t name[80] = L"\\\\.\\pipe\\nico-v-ffmpeg-";
    if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(&guid, id, ARRAYSIZE(id))) return FALSE;
    if (wcscat_s(name, ARRAYSIZE(name), id)) return FALSE;
    child->read.hEvent = CreateEventW(NULL, TRUE, FALSE, NULL);
    child->read_buffer = HeapAlloc(GetProcessHeap(), 0, NICO_FFMPEG_PIPE_CHUNK);
    if (!child->read.hEvent || !child->read_buffer) return FALSE;
    child->output = CreateNamedPipeW(name,
            PIPE_ACCESS_INBOUND | FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE,
            PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
            1, 0, 4096, 0, NULL);
    if (child->output == INVALID_HANDLE_VALUE) return FALSE;
    *writer = CreateFileW(name, GENERIC_WRITE, 0, security, OPEN_EXISTING, 0, NULL);
    if (*writer == INVALID_HANDLE_VALUE) return FALSE;
    ULONG connected_pid = 0;
    if (!GetNamedPipeClientProcessId(child->output, &connected_pid)
            || connected_pid != GetCurrentProcessId()) return FALSE;

    /* CreateFile connected the only instance before the explicit server call. */
    OVERLAPPED connect = {0};
    connect.hEvent = child->read.hEvent;
    if (ConnectNamedPipe(child->output, &connect)) return TRUE;
    DWORD error = GetLastError();
    if (error == ERROR_PIPE_CONNECTED) return TRUE;
    if (error == ERROR_IO_PENDING) {
        DWORD transferred;
        CancelIoEx(child->output, &connect);
        GetOverlappedResult(child->output, &connect, &transferred, TRUE);
    }
    return FALSE;
}

static void nico_ffmpeg_close_reader(NicoFfmpegChild *child) {
    if (child->read_pending) {
        DWORD transferred;
        CancelIoEx(child->output, &child->read);
        GetOverlappedResult(child->output, &child->read, &transferred, TRUE);
        child->read_pending = FALSE;
    }
    nico_ffmpeg_close_handle(child->output);
    nico_ffmpeg_close_handle(child->read.hEvent);
    if (child->read_buffer) HeapFree(GetProcessHeap(), 0, child->read_buffer);
    child->output = child->read.hEvent = NULL;
    child->read_buffer = NULL;
}

static int nico_ffmpeg_start(NicoFfmpegChild *child, const wchar_t *exe,
        wchar_t *command, const wchar_t *directory, wchar_t *environment, int event_driven, int capture_diagnostics) {
    SECURITY_ATTRIBUTES security = { sizeof(security), NULL, TRUE };
    STARTUPINFOEXW startup = {0};
    PROCESS_INFORMATION process = {0};
    HANDLE output_write = NULL;
    HANDLE null_io = INVALID_HANDLE_VALUE;
    HANDLE diagnostics_write = NULL;
    HANDLE inherited[3];
    SIZE_T size = 0;
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = {0};
    BOOL attributes_ready = FALSE;
    BOOL started = FALSE;
    *child = (NicoFfmpegChild){0};
    // The parent catalog has a forced-close path for an unresponsive player.
    // Bind each tool before it runs, so player exit also sweeps the tool tree.
    child->job = CreateJobObjectW(NULL, NULL);
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!child->job || !SetInformationJobObject(child->job, JobObjectExtendedLimitInformation,
                                                 &limits, sizeof(limits))) goto done;

    if (event_driven) {
        if (!nico_ffmpeg_async_pipe(child, &output_write, &security)) goto done;
    } else if (!CreatePipe(&child->output, &output_write, &security, 0)
            || !SetHandleInformation(child->output, HANDLE_FLAG_INHERIT, 0)) goto done;
    null_io = CreateFileW(L"NUL", GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                         &security, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (null_io == INVALID_HANDLE_VALUE) goto done;
    if (capture_diagnostics
            && (!CreatePipe(&child->diagnostics, &diagnostics_write, &security, 16 * 1024)
                || !SetHandleInformation(child->diagnostics, HANDLE_FLAG_INHERIT, 0))) goto done;

    InitializeProcThreadAttributeList(NULL, 1, 0, &size);
    if (!size) goto done;
    startup.lpAttributeList = HeapAlloc(GetProcessHeap(), 0, size);
    if (!startup.lpAttributeList
            || !InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &size)) goto done;
    attributes_ready = TRUE;
    inherited[0] = output_write;
    inherited[1] = null_io;
    inherited[2] = diagnostics_write;
    if (!UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                  inherited, (capture_diagnostics ? 3 : 2) * sizeof(HANDLE),
                                  NULL, NULL)) goto done;
    startup.StartupInfo.cb = sizeof(startup);
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.StartupInfo.hStdInput = null_io;
    startup.StartupInfo.hStdOutput = output_write;
    startup.StartupInfo.hStdError = capture_diagnostics ? diagnostics_write : null_io;
    started = CreateProcessW(exe, command, NULL, NULL, TRUE,
            EXTENDED_STARTUPINFO_PRESENT | CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT | CREATE_SUSPENDED,
            environment, directory, &startup.StartupInfo, &process);

done:
    if (attributes_ready) DeleteProcThreadAttributeList(startup.lpAttributeList);
    if (startup.lpAttributeList) HeapFree(GetProcessHeap(), 0, startup.lpAttributeList);
    nico_ffmpeg_close_handle(output_write);
    nico_ffmpeg_close_handle(null_io);
    nico_ffmpeg_close_handle(diagnostics_write);
    if (started) {
        BOOL bound = AssignProcessToJobObject(child->job, process.hProcess);
        BOOL running = bound && ResumeThread(process.hThread) != (DWORD)-1;
        CloseHandle(process.hThread);
        if (running) {
            child->process = process.hProcess;
            return 1;
        }
        TerminateProcess(process.hProcess, 1);
        WaitForSingleObject(process.hProcess, INFINITE);
        CloseHandle(process.hProcess);
    }
    nico_ffmpeg_close_handle(child->job);
    child->job = NULL;
    nico_ffmpeg_close_reader(child);
    nico_ffmpeg_close_handle(child->diagnostics);
    child->diagnostics = NULL;
    return 0;
}

/* Return bytes available immediately, 0 while idle, or -1 on a read failure. */
static int nico_ffmpeg_poll_pipe(HANDLE pipe, unsigned char *out, int capacity) {
    DWORD available = 0, read = 0;
    if (!PeekNamedPipe(pipe, NULL, 0, NULL, &available, NULL))
        return GetLastError() == ERROR_BROKEN_PIPE ? 0 : -1;
    if (!available) return 0;
    if (!ReadFile(pipe, out, available < (DWORD)capacity ? available : (DWORD)capacity, &read, NULL))
        return GetLastError() == ERROR_BROKEN_PIPE ? 0 : -1;
    return (int)read;
}

static int nico_ffmpeg_read(NicoFfmpegChild *child, unsigned char *out, int capacity) {
    return nico_ffmpeg_poll_pipe(child->output, out, capacity);
}

static int nico_ffmpeg_read_diagnostics(NicoFfmpegChild *child, unsigned char *out, int capacity) {
    return nico_ffmpeg_poll_pipe(child->diagnostics, out, capacity);
}

static int nico_ffmpeg_read_error(DWORD error) {
    return error == ERROR_BROKEN_PIPE || error == ERROR_HANDLE_EOF
        || error == ERROR_PIPE_NOT_CONNECTED ? NICO_FFMPEG_PIPE_EOF : -1;
}

/* A timeout only lets the worker check its cancellation/deadline. Leave that
 * read pending and wake on data without an extra sleep or a second read. */
static int nico_ffmpeg_read_wait(NicoFfmpegChild *child, DWORD wait_ms) {
    DWORD read = 0;
    if (!child->read_pending) {
        HANDLE event = child->read.hEvent;
        child->read = (OVERLAPPED){0};
        child->read.hEvent = event;
        if (!ResetEvent(event)) return -1;
        if (ReadFile(child->output, child->read_buffer, NICO_FFMPEG_PIPE_CHUNK, &read, &child->read))
            return read ? (int)read : NICO_FFMPEG_PIPE_EOF;
        DWORD error = GetLastError();
        if (error != ERROR_IO_PENDING) return nico_ffmpeg_read_error(error);
        child->read_pending = TRUE;
    }
    DWORD state = WaitForSingleObject(child->read.hEvent, wait_ms);
    if (state == WAIT_TIMEOUT) return 0;
    if (state != WAIT_OBJECT_0) return -1;
    BOOL success = GetOverlappedResult(child->output, &child->read, &read, FALSE);
    DWORD error = success ? ERROR_SUCCESS : GetLastError();
    if (error == ERROR_IO_INCOMPLETE) return -1; /* Cleanup still owns the pending read. */
    child->read_pending = FALSE;
    if (!success) return nico_ffmpeg_read_error(error);
    return read ? (int)read : NICO_FFMPEG_PIPE_EOF;
}

static unsigned char *nico_ffmpeg_read_buffer(NicoFfmpegChild *child) {
    return child->read_buffer;
}

static int nico_ffmpeg_wait_exit(NicoFfmpegChild *child, DWORD wait_ms) {
    DWORD state = WaitForSingleObject(child->process, wait_ms);
    return state == WAIT_TIMEOUT ? 1 : state == WAIT_OBJECT_0 ? 0 : -1;
}

static int nico_ffmpeg_status(NicoFfmpegChild *child) {
    return nico_ffmpeg_wait_exit(child, 0);
}

static int nico_ffmpeg_success(NicoFfmpegChild *child) {
    DWORD code = 1;
    return GetExitCodeProcess(child->process, &code) && code == 0;
}

static void nico_ffmpeg_end(NicoFfmpegChild *child) {
    if (child->process && nico_ffmpeg_status(child) == 1) {
        TerminateProcess(child->process, 1);
        WaitForSingleObject(child->process, INFINITE);
    }
    nico_ffmpeg_close_reader(child);
    nico_ffmpeg_close_handle(child->process);
    nico_ffmpeg_close_handle(child->job);
    nico_ffmpeg_close_handle(child->diagnostics);
    child->process = child->job = child->diagnostics = NULL;
}
#endif
