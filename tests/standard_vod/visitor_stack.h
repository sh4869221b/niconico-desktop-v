// Included only in the hosted Visitor diagnostic build. Observe the fault
// before Windows dispatch, and leave its disposition to the normal handlers.
#include <windows.h>
#include <stdio.h>
#include <stdint.h>
#include <wchar.h>

extern const char *visitor_gc_region(void *);

static HANDLE visitor_report = INVALID_HANDLE_VALUE;
static volatile LONG visitor_fault_count;

static LONG CALLBACK visitor_trace_fault(EXCEPTION_POINTERS *p) {
    if (p->ExceptionRecord->ExceptionCode != EXCEPTION_ACCESS_VIOLATION ||
        InterlockedIncrement(&visitor_fault_count) > 4) return EXCEPTION_CONTINUE_SEARCH;
    if (p->ExceptionRecord->NumberParameters >= 2) {
        void *at = (void *)p->ExceptionRecord->ExceptionInformation[1];
        MEMORY_BASIC_INFORMATION page = {0};
        VirtualQuery(at, &page, sizeof page);
        char record[128];
        DWORD written;
        int n = snprintf(record, sizeof record, "region %s operation=%lu state=%lx type=%lx protect=%lx\n",
                         visitor_gc_region(at), (DWORD)p->ExceptionRecord->ExceptionInformation[0],
                         page.State, page.Type, page.Protect);
        if (n > 0 && n < (int)sizeof record)
            WriteFile(visitor_report, record, (DWORD)n, &written, NULL);
    }
    void *frames[33] = {p->ExceptionRecord->ExceptionAddress};
    USHORT count = CaptureStackBackTrace(0, 32, frames + 1, NULL);
    for (int i = 0; i <= count; ++i) {
        MEMORY_BASIC_INFORMATION region;
        char path[MAX_PATH], line[MAX_PATH + 64];
        if (!VirtualQuery(frames[i], &region, sizeof region) || region.Type != MEM_IMAGE) continue;
        DWORD n = GetModuleFileNameA((HMODULE)region.AllocationBase, path, MAX_PATH);
        if (!n || n >= MAX_PATH) continue;
        const char *leaf = strrchr(path, '\\');
        int len = snprintf(line, sizeof line, "%d %s %llx\n", i, leaf ? leaf + 1 : path,
                           (unsigned long long)((uintptr_t)frames[i] - (uintptr_t)region.AllocationBase));
        DWORD written;
        if (len > 0 && len < (int)sizeof line)
            WriteFile(visitor_report, line, (DWORD)len, &written, NULL);
    }
    return EXCEPTION_CONTINUE_SEARCH;
}

__attribute__((constructor)) static void visitor_setup_fault_trace(void) {
    if (!wcsstr(GetCommandLineW(), L"--watch-ui-fixture")) return;
    wchar_t path[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(L"NICO_WATCH_UI_TRACE", path, MAX_PATH);
    if (!n || n >= MAX_PATH - 8) return;
    wcscat(path, L".fault");
    visitor_report = CreateFileW(path, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_NEW,
                                 FILE_ATTRIBUTE_NORMAL, NULL);
    if (visitor_report != INVALID_HANDLE_VALUE)
        AddVectoredExceptionHandler(0, visitor_trace_fault);
}
