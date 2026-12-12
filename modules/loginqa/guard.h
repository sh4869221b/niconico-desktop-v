#ifndef NICO_LOGIN_QA_GUARD_H
#define NICO_LOGIN_QA_GUARD_H
#include <windows.h>
#include <shlobj.h>
#include <userenv.h>
#include <wchar.h>

// WebView2 can replace the requested data folder before the environment callback.
// This QA build only supports hosts without browser policy overrides.
static BOOL nico_qa_policy_clear(void) {
    const HKEY hives[] = { HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE };
    const REGSAM views[] = { KEY_WOW64_32KEY, KEY_WOW64_64KEY };
    for (size_t i = 0; i < ARRAYSIZE(hives); ++i) {
        for (size_t j = 0; j < ARRAYSIZE(views); ++j) {
            HKEY key;
            LSTATUS rc = RegOpenKeyExW(hives[i], L"Software\\Policies\\Microsoft\\Edge\\WebView2",
                0, KEY_QUERY_VALUE | views[j], &key);
            if (rc == ERROR_SUCCESS) RegCloseKey(key);
            if (rc != ERROR_FILE_NOT_FOUND && rc != ERROR_PATH_NOT_FOUND) return FALSE;
        }
    }
    return TRUE;
}

// Inspect a component without following it. Keep directory handles open until
// process exit, excluding rename/delete while the app and browser use the path.
static HANDLE nico_qa_directory(const wchar_t *path, BY_HANDLE_FILE_INFORMATION *info) {
    HANDLE h = CreateFileW(path, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE,
        NULL, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS, NULL);
    if (h == INVALID_HANDLE_VALUE) return h;
    wchar_t final[MAX_PATH + 4];
    DWORD n = GetFinalPathNameByHandleW(h, final, ARRAYSIZE(final), 0);
    DWORD error = ERROR_SUCCESS;
    if (!n) error = GetLastError();
    else if (n < 4 || n >= ARRAYSIZE(final) || wcsncmp(final, L"\\\\?\\", 4) ||
             wcscmp(final + 4, path)) error = ERROR_INVALID_NAME;
    else if (!GetFileInformationByHandle(h, info)) error = GetLastError();
    else if (!(info->dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ||
             (info->dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) error = ERROR_INVALID_DATA;
    else return h;
    CloseHandle(h);
    SetLastError(error);
    return INVALID_HANDLE_VALUE;
}

// Return only the failing operation, whether it was under WebView2 and a
// Win32 error number. The launcher never receives file names or user data.
enum nico_qa_operation {
    QA_LIMIT = 1, QA_FIND, QA_REPARSE, QA_DIRECTORY, QA_OPEN, QA_INFO,
    QA_LINK_COUNT, QA_TYPE, QA_NEXT, QA_LOCK_OPEN, QA_LOCK_INFO, QA_LOCK_TYPE
};

static int nico_qa_failure(enum nico_qa_operation op, BOOL browser, DWORD error) {
    return ((int)op << 16) | (browser ? 1 << 24 : 0) | (int)(error > 0xffff ? 0xffff : error);
}

// Inspect only metadata. Every failure stops the scan, including changes
// between enumeration and opening a handle.
static int nico_qa_tree(const wchar_t *dir, unsigned depth, unsigned *remaining, BOOL browser) {
    wchar_t path[MAX_PATH];
    if (depth > 32 || wcslen(dir) + 3 > ARRAYSIZE(path)) return nico_qa_failure(QA_LIMIT, browser, 0);
    wcscpy(path, dir);
    wcscat(path, L"\\*");
    WIN32_FIND_DATAW item;
    HANDLE search = FindFirstFileW(path, &item);
    if (search == INVALID_HANDLE_VALUE) return nico_qa_failure(QA_FIND, browser, GetLastError());
    int result = 0;
    do {
        if (!wcscmp(item.cFileName, L".") || !wcscmp(item.cFileName, L"..")) continue;
        BOOL web = browser || (!depth && !wcscmp(item.cFileName, L"WebView2"));
        if (!*remaining || wcslen(dir) + wcslen(item.cFileName) + 2 > ARRAYSIZE(path)) {
            result = nico_qa_failure(QA_LIMIT, web, 0);
            break;
        }
        if (item.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) {
            result = nico_qa_failure(QA_REPARSE, web, 0);
            break;
        }
        --*remaining;
        wcscpy(path + wcslen(dir) + 1, item.cFileName);
        BY_HANDLE_FILE_INFORMATION info;
        if (item.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
            HANDLE h = nico_qa_directory(path, &info);
            if (h == INVALID_HANDLE_VALUE) {
                result = nico_qa_failure(QA_DIRECTORY, web, GetLastError());
                break;
            }
            result = nico_qa_tree(path, depth + 1, remaining, web);
            CloseHandle(h);
        } else {
            HANDLE h = CreateFileW(path, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE,
                NULL, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
            if (h == INVALID_HANDLE_VALUE) {
                result = nico_qa_failure(QA_OPEN, web, GetLastError());
                break;
            }
            if (!GetFileInformationByHandle(h, &info))
                result = nico_qa_failure(QA_INFO, web, GetLastError());
            else if (info.nNumberOfLinks != 1)
                result = nico_qa_failure(QA_LINK_COUNT, web, 0);
            else if (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))
                result = nico_qa_failure(QA_TYPE, web, 0);
            CloseHandle(h);
        }
        if (result) break;
    } while (FindNextFileW(search, &item));
    DWORD last = GetLastError();
    if (!result && last != ERROR_NO_MORE_FILES) result = nico_qa_failure(QA_NEXT, browser, last);
    FindClose(search);
    return result;
}

static BOOL nico_qa_root(wchar_t *root, BOOL launcher) {
    wchar_t path[MAX_PATH];
    // Shell folders containing %USERPROFILE% can expand differently in our
    // sanitized process. Resolve only the OS directory name on every launch,
    // and require the launcher's known folder to match the standard layout.
    // The pseudo-handle refers to this process; no other process is opened.
    DWORD capacity = MAX_PATH;
    if (!nico_qa_policy_clear() ||
        !GetUserProfileDirectoryW(GetCurrentProcessToken(), root, &capacity) ||
        wcslen(root) < 4 || wcslen(root) > MAX_PATH - 100 || root[1] != L':' || root[2] != L'\\') return FALSE;
    wcscat(root, L"\\AppData\\Local");
    if (launcher &&
        (FAILED(SHGetFolderPathW(NULL, CSIDL_LOCAL_APPDATA | CSIDL_FLAG_DONT_VERIFY, NULL, 0, path)) ||
         wcscmp(path, root))) return FALSE;
    wchar_t drive[] = {root[0], L':', L'\\', 0};
    wchar_t fs[32];
    if (GetDriveTypeW(drive) != DRIVE_FIXED ||
        !GetVolumeInformationW(drive, NULL, 0, NULL, NULL, NULL, fs, ARRAYSIZE(fs)) ||
        wcscmp(fs, L"NTFS")) return FALSE;
    BY_HANDLE_FILE_INFORMATION info;
    for (wchar_t *p = root + 3; ; ++p) {
        if (*p && *p != L'\\') continue;
        wchar_t saved = *p;
        *p = 0;
        if (nico_qa_directory(root, &info) == INVALID_HANDLE_VALUE) return FALSE;
        *p = saved;
        if (!saved) break;
    }
#ifdef NICO_LOGIN_QA_CI
    wcscat(root, L"\\NicoV-LoginQA-v2-20261212-CI");
#else
    wcscat(root, L"\\NicoV-LoginQA-v2-20261212");
#endif
    BOOL fresh = launcher && CreateDirectoryW(root, NULL);
    if (launcher && !fresh && GetLastError() != ERROR_ALREADY_EXISTS) return FALSE;

    // Record NTFS identities so replacing even a plain directory is rejected.
    const wchar_t *suffixes[] = { L"", L"\\NiconicoDesktopV", L"\\WebView2" };
    DWORD identity[10] = {0x51415632};
    for (size_t i = 0; i < ARRAYSIZE(suffixes); ++i) {
        wcscpy(path, root);
        wcscat(path, suffixes[i]);
        if (fresh && i && !CreateDirectoryW(path, NULL)) return FALSE;
        if (nico_qa_directory(path, &info) == INVALID_HANDLE_VALUE) return FALSE;
        identity[1 + 3*i] = info.dwVolumeSerialNumber;
        identity[2 + 3*i] = info.nFileIndexHigh;
        identity[3 + 3*i] = info.nFileIndexLow;
    }
    wcscpy(path, root);
    wcscat(path, L"\\LoginQA.id");
    HANDLE marker = CreateFileW(path, fresh ? GENERIC_WRITE : GENERIC_READ, FILE_SHARE_READ,
        NULL, fresh ? CREATE_NEW : OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (marker == INVALID_HANDLE_VALUE) return FALSE;
    DWORD stored[10], count = 0;
    BOOL valid = GetFileInformationByHandle(marker, &info) && info.nNumberOfLinks == 1 &&
        !(info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT);
    if (fresh) {
        valid = valid && WriteFile(marker, identity, sizeof identity, &count, NULL) &&
            count == sizeof identity && FlushFileBuffers(marker);
    } else {
        valid = valid && !info.nFileSizeHigh && info.nFileSizeLow == sizeof stored &&
            ReadFile(marker, stored, sizeof stored, &count, NULL) && count == sizeof stored &&
            !memcmp(stored, identity, sizeof identity);
    }
    CloseHandle(marker);
    if (!valid) return FALSE;
    return TRUE;
}

// Only the verified player child uses this fresh sibling of the QA store.
// MF's HTTP cache can create a junction under USERPROFILE. Keep the existing
// catalog guard strict and pin this directory until child exit as for the root.
// Never adopt, traverse for cleanup, or reuse a previous playback directory.
static BOOL nico_qa_player_scratch(const wchar_t *path) {
    BY_HANDLE_FILE_INFORMATION info;
    unsigned empty = 0;
    if (wcslen(path) + 64 > MAX_PATH || !CreateDirectoryW(path, NULL) ||
        nico_qa_directory(path, &info) == INVALID_HANDLE_VALUE ||
        nico_qa_tree(path, 0, &empty, FALSE) != 0) return FALSE;
    return SetEnvironmentVariableW(L"USERPROFILE", path) &&
           SetEnvironmentVariableW(L"TEMP", path) &&
           SetEnvironmentVariableW(L"TMP", path) &&
           SetEnvironmentVariableW(L"TMPDIR", path);
}

// Keep the exclusive guard with the catalog, even if the launcher closes.
// The GUI validates the tree itself before opening the library or browser.
static int nico_qa_catalog(const wchar_t *root) {
    wchar_t path[MAX_PATH];
    BY_HANDLE_FILE_INFORMATION info;
    if (wcslen(root) > MAX_PATH - 32) return nico_qa_failure(QA_LIMIT, FALSE, 0);
    unsigned remaining = 50000;
    int result = nico_qa_tree(root, 0, &remaining, FALSE);
    if (result) return result;
    wcscpy(path, root);
    wcscat(path, L"\\LoginQA.lock");
    HANDLE guard = CreateFileW(path, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_ALWAYS,
        FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (guard == INVALID_HANDLE_VALUE) return nico_qa_failure(QA_LOCK_OPEN, FALSE, GetLastError());
    if (!GetFileInformationByHandle(guard, &info)) return nico_qa_failure(QA_LOCK_INFO, FALSE, GetLastError());
    if (info.nNumberOfLinks != 1 || (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT))
        return nico_qa_failure(QA_LOCK_TYPE, FALSE, 0);
    return 0;
}
#endif
