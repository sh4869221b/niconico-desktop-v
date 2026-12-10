#ifndef NICO_PACED_WINDOWS_H
#define NICO_PACED_WINDOWS_H

#include <windows.h>
#include <psapi.h>
#include <stdint.h>

static HANDLE nico_pace_open(const WCHAR *path) {
    HANDLE file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL,
                             OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (file == INVALID_HANDLE_VALUE) return NULL;
    BY_HANDLE_FILE_INFORMATION info;
    if (GetFileType(file) != FILE_TYPE_DISK ||
        !GetFileInformationByHandle(file, &info) ||
        info.nNumberOfLinks != 1 ||
        (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) {
        CloseHandle(file);
        return NULL;
    }
    return file;
}

static void nico_pace_close(HANDLE handle) {
    CloseHandle(handle);
}

static int nico_pace_pair(void) {
    SYSTEM_LOGICAL_PROCESSOR_INFORMATION items[128];
    DWORD size = sizeof(items);
    DWORD_PTR allowed, system;
    if (GetActiveProcessorGroupCount() != 1 ||
        !GetProcessAffinityMask(GetCurrentProcess(), &allowed, &system) ||
        !GetLogicalProcessorInformation(items, &size)) return -1;
    int first = -1;
    for (DWORD i = 0; i < size / sizeof(items[0]); ++i) {
        if (items[i].Relationship != RelationProcessorCore) continue;
        DWORD_PTR mask = items[i].ProcessorMask & allowed;
        if (!mask) continue;
        for (int cpu = 0; cpu < 64; ++cpu) {
            if (!(mask & ((DWORD_PTR)1 << cpu))) continue;
            if (first >= 0) return first * 64 + cpu;
            first = cpu;
            break;
        }
    }
    return -1;
}

static int64_t nico_pace_file_size(HANDLE file) {
    LARGE_INTEGER length;
    return GetFileSizeEx(file, &length) ? length.QuadPart : -1;
}

static int nico_pace_read(HANDLE file, int64_t offset, void *bytes, DWORD length) {
    LARGE_INTEGER where;
    DWORD got;
    where.QuadPart = offset;
    return SetFilePointerEx(file, where, NULL, FILE_BEGIN) &&
           ReadFile(file, bytes, length, &got, NULL) && got == length;
}

static int nico_pace_pin(int cpu) {
    if (cpu >= 64 || GetActiveProcessorGroupCount() != 1) return 0;
    DWORD_PTR wanted = (DWORD_PTR)1 << cpu;
    HANDLE thread = GetCurrentThread();
    GROUP_AFFINITY actual;
    return SetThreadAffinityMask(thread, wanted) != 0 &&
           GetThreadGroupAffinity(thread, &actual) && actual.Group == 0 &&
           actual.Mask == wanted && GetCurrentProcessorNumber() == (DWORD)cpu;
}

static uint64_t nico_pace_filetime(FILETIME time) {
    return ((uint64_t)time.dwHighDateTime << 32) | time.dwLowDateTime;
}

static int64_t nico_pace_thread_ns(void) {
    FILETIME created, exited, kernel, user;
    if (!GetThreadTimes(GetCurrentThread(), &created, &exited, &kernel, &user)) return -1;
    return (int64_t)((nico_pace_filetime(kernel) + nico_pace_filetime(user)) * 100);
}

static HANDLE nico_pace_timer(void) {
    // CREATE_WAITABLE_TIMER_HIGH_RESOLUTION on Windows 10 1803 / Server 2022.
    return CreateWaitableTimerExW(NULL, NULL, 0x2, TIMER_MODIFY_STATE | SYNCHRONIZE);
}

static int nico_pace_wait(HANDLE timer, int64_t ns) {
    LARGE_INTEGER due;
    due.QuadPart = -((ns + 99) / 100);
    return SetWaitableTimer(timer, &due, 0, NULL, NULL, FALSE) &&
           WaitForSingleObject(timer, INFINITE) == WAIT_OBJECT_0;
}

static uint64_t nico_pace_rss_kib(void) {
    PROCESS_MEMORY_COUNTERS counters;
    counters.cb = sizeof(counters);
    if (!K32GetProcessMemoryInfo(GetCurrentProcess(), &counters, counters.cb)) return 0;
    return counters.PeakWorkingSetSize / 1024;
}

#endif
