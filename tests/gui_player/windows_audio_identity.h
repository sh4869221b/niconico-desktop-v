#pragma once
#include "windows_audio_kit.h"
#include <cwchar>

struct Handle {
    HANDLE value = nullptr;
    ~Handle() { if (value && value != INVALID_HANDLE_VALUE) CloseHandle(value); }
    explicit operator bool() const { return value && value != INVALID_HANDLE_VALUE; }
};

static unsigned long long created(HANDLE process) {
    FILETIME start{}, end{}, kernel{}, user{};
    if (!GetProcessTimes(process, &start, &end, &kernel, &user)) return 0;
    return (static_cast<unsigned long long>(start.dwHighDateTime) << 32) | start.dwLowDateTime;
}

static unsigned long long decimal(const wchar_t *arg) {
    if (!*arg || wcsspn(arg, L"0123456789") != wcslen(arg)) return 0;
    errno = 0;
    auto value = wcstoull(arg, nullptr, 10);
    return errno ? 0 : value;
}

static bool local_path(const wstring &path) {
    // Match the local MP4 entry's restricted path spelling.
    return path.size() >= 4 && path[1] == L':' && path[2] == L'\\'
        && path.find_first_not_of(L"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789\\ ._-", 2) == wstring::npos;
}

static bool same_player(HANDLE handle, const wstring &exe, unsigned long long start) {
    wchar_t image[MAX_PATH];
    DWORD size = MAX_PATH;
    return handle && start && created(handle) == start
        && WaitForSingleObject(handle, 0) == WAIT_TIMEOUT
        && QueryFullProcessImageNameW(handle, 0, image, &size)
        && CompareStringOrdinal(exe.c_str(), static_cast<int>(exe.size()), image, static_cast<int>(size), TRUE) == CSTR_EQUAL;
}
