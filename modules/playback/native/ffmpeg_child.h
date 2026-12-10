/* Experimental FFmpeg process runner. Win32 pipes carry binary NUT bytes. */
#ifndef NICO_FFMPEG_CHILD_H
#define NICO_FFMPEG_CHILD_H
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0601
#endif
#include <windows.h>

typedef struct {
    HANDLE process;
    HANDLE output;
    HANDLE job;
} NicoFfmpegChild;

static void nico_ffmpeg_close_handle(HANDLE handle) {
    if (handle && handle != INVALID_HANDLE_VALUE) CloseHandle(handle);
}

static int nico_ffmpeg_start(NicoFfmpegChild *child, const wchar_t *exe,
        wchar_t *command, const wchar_t *directory, wchar_t *environment) {
    SECURITY_ATTRIBUTES security = { sizeof(security), NULL, TRUE };
    STARTUPINFOEXW startup = {0};
    PROCESS_INFORMATION process = {0};
    HANDLE output_write = NULL;
    HANDLE null_io = INVALID_HANDLE_VALUE;
    HANDLE inherited[2];
    SIZE_T size = 0;
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = {0};
    BOOL attributes_ready = FALSE;
    BOOL started = FALSE;
    child->process = child->output = child->job = NULL;
    // The parent catalog has a forced-close path for an unresponsive player.
    // Bind each tool before it runs, so player exit also sweeps the tool tree.
    child->job = CreateJobObjectW(NULL, NULL);
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!child->job || !SetInformationJobObject(child->job, JobObjectExtendedLimitInformation,
                                                 &limits, sizeof(limits))) goto done;

    if (!CreatePipe(&child->output, &output_write, &security, 0)
            || !SetHandleInformation(child->output, HANDLE_FLAG_INHERIT, 0)) goto done;
    null_io = CreateFileW(L"NUL", GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                         &security, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (null_io == INVALID_HANDLE_VALUE) goto done;

    InitializeProcThreadAttributeList(NULL, 1, 0, &size);
    if (!size) goto done;
    startup.lpAttributeList = HeapAlloc(GetProcessHeap(), 0, size);
    if (!startup.lpAttributeList
            || !InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &size)) goto done;
    attributes_ready = TRUE;
    inherited[0] = output_write;
    inherited[1] = null_io;
    if (!UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                  inherited, sizeof(inherited), NULL, NULL)) goto done;
    startup.StartupInfo.cb = sizeof(startup);
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.StartupInfo.hStdInput = null_io;
    startup.StartupInfo.hStdOutput = output_write;
    startup.StartupInfo.hStdError = null_io;
    started = CreateProcessW(exe, command, NULL, NULL, TRUE,
            EXTENDED_STARTUPINFO_PRESENT | CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT | CREATE_SUSPENDED,
            environment, directory, &startup.StartupInfo, &process);

done:
    if (attributes_ready) DeleteProcThreadAttributeList(startup.lpAttributeList);
    if (startup.lpAttributeList) HeapFree(GetProcessHeap(), 0, startup.lpAttributeList);
    nico_ffmpeg_close_handle(output_write);
    nico_ffmpeg_close_handle(null_io);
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
    nico_ffmpeg_close_handle(child->output);
    child->output = NULL;
    return 0;
}

/* Return bytes available immediately, 0 while idle, or -1 on a read failure. */
static int nico_ffmpeg_read(NicoFfmpegChild *child, unsigned char *out, int capacity) {
    DWORD available = 0, read = 0;
    if (!PeekNamedPipe(child->output, NULL, 0, NULL, &available, NULL))
        return GetLastError() == ERROR_BROKEN_PIPE ? 0 : -1;
    if (!available) return 0;
    if (!ReadFile(child->output, out, available < (DWORD)capacity ? available : (DWORD)capacity,
                  &read, NULL))
        return GetLastError() == ERROR_BROKEN_PIPE ? 0 : -1;
    return (int)read;
}

static int nico_ffmpeg_pending(NicoFfmpegChild *child) {
    DWORD available = 0;
    return PeekNamedPipe(child->output, NULL, 0, NULL, &available, NULL) && available > 0;
}

static int nico_ffmpeg_status(NicoFfmpegChild *child) {
    DWORD state = WaitForSingleObject(child->process, 0);
    return state == WAIT_TIMEOUT ? 1 : state == WAIT_OBJECT_0 ? 0 : -1;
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
    nico_ffmpeg_close_handle(child->process);
    nico_ffmpeg_close_handle(child->output);
    nico_ffmpeg_close_handle(child->job);
}
#endif
