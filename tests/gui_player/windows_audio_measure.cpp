// Measurement and local test-player launch. This executable has no window API.
#include "windows_audio_kit.h"
#include "audio_stats.h"
#include "fixture_hashes.h"
#include <audioclient.h>
#include <cstdio>
#include <cwchar>
#include <limits>

int capture(DWORD pid, AudioStats &stats, HRESULT *failure);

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

static void print_path(const wstring &path) {
    putchar('"');
    for (auto ch : path) {
        if (ch == L'\\') putchar('\\');
        putchar(static_cast<char>(ch));
    }
    putchar('"');
}

static int reject(const char *reason) {
    printf("{\"result\":1,\"reason\":\"%s\"}\n", reason);
    return 1;
}

static int launch(const wstring &directory, const wstring &exe, const wstring &clip) {
    auto args = L"\"" + exe + L"\" --local-video";
    STARTUPINFOW startup{sizeof(STARTUPINFOW)};
    PROCESS_INFORMATION process{};
    if (!SetEnvironmentVariableW(L"NICO_MF_TEST_TRACE", L"")
        || !SetEnvironmentVariableW(L"NICO_MF_VOLUME_TRACE", L"")
        || !SetEnvironmentVariableW(L"FONTCONFIG_PATH", directory.c_str())
        || !SetEnvironmentVariableW(L"FONTCONFIG_FILE", (directory + L"\\fonts.conf").c_str())
        || !SetEnvironmentVariableW(L"NICONICO_UI_FONT", (directory + L"\\NotoSansCJKjp-Regular.otf").c_str())
        || !CreateProcessW(exe.c_str(), args.data(), nullptr, nullptr, FALSE, DETACHED_PROCESS,
                          nullptr, directory.c_str(), &startup, &process))
        return reject("launch");
    Handle process_handle{process.hProcess}, thread{process.hThread};
    auto start = created(process_handle.value);
    if (!start) return reject("creation_time");
    printf("{\"result\":0,\"pid\":%lu,\"created\":\"%llu\",\"player\":", process.dwProcessId, start);
    print_path(exe);
    printf(",\"clip\":");
    print_path(clip);
    puts("}");
    return 0;
}

static int measure(const wstring &exe, DWORD pid, unsigned long long start, bool tone) {
    Handle process{OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, pid)};
    wchar_t image[MAX_PATH];
    DWORD size = MAX_PATH;
    if (!process || !start || created(process.value) != start
        || WaitForSingleObject(process.value, 0) != WAIT_TIMEOUT
        || !QueryFullProcessImageNameW(process.value, 0, image, &size)
        || CompareStringOrdinal(exe.c_str(), static_cast<int>(exe.size()), image, static_cast<int>(size), TRUE) != CSTR_EQUAL)
        return reject("process_identity");

    auto hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (FAILED(hr)) return reject("com");
    auto host = host_audio();
    AudioStats stats;
    HRESULT failure = S_OK;
    int captured = host.unavailable() ? 0 : capture(pid, stats, &failure) == 0;
    CoUninitialize();
    if (WaitForSingleObject(process.value, 0) != WAIT_TIMEOUT) return reject("process_exited");

    bool complete = captured && stats.complete();
    int result = host.unavailable() || failure == AUDCLNT_E_SERVICE_NOT_RUNNING
        ? 3 : !complete ? 4 : stats.matches(tone) ? 0 : 2;
    const auto &left = stats.intervals[0], &right = stats.intervals[1];
    printf("{\"result\":%d,\"pid\":%lu,\"expect\":\"%s\",\"attempted\":%d,"
           "\"audio_service\":%lu,\"endpoint_builder\":%lu,\"render_hresult\":%lu,"
           "\"active_render\":%d,\"capture_hresult\":%lu,\"capture_frames\":%u,"
           "\"nonzero_frames\":%u,\"peak_s16\":%u,\"strong_left\":%u,\"strong_right\":%u,"
           "\"band_left\":%d,\"band_right\":%d,\"quiet_frames\":%u,\"longest_quiet\":%u,"
           "\"silent_frames\":%u,\"packets\":%u,\"wall_ms\":%u,\"timing_errors\":%u,\"qpc_rate\":%u,"
           "\"silent_packets\":%u,\"silent_runs\":%u,\"first_silent\":%u,\"silent_end\":%u,"
           "\"quiet_prefix\":%u,\"quiet_suffix\":%u,\"longest_quiet_at\":%u,"
           "\"crossings\":[%u,%u],\"first_crossing\":[%u,%u],\"last_crossing\":[%u,%u],"
           "\"long_periods\":[%u,%u],\"max_period\":[%u,%u],\"max_at\":[%u,%u],"
           "\"regular_millihz\":[%u,%u],\"hz_left\":%u,\"hz_right\":%u,\"discontinuities\":%u,\"complete\":%d}\n",
           result, pid, tone ? "signal" : "silence", !host.unavailable(),
           host.audio, host.builder, static_cast<unsigned long>(host.hr), host.active_render,
           static_cast<unsigned long>(failure), stats.frames, stats.nonzero, stats.peak,
           stats.strong[0], stats.strong[1],
           stats.strong[0] ? stats.band[0].strongest() : 0, stats.strong[1] ? stats.band[1].strongest() : 0,
           stats.quiet_frames, stats.longest_quiet, stats.silent_frames, stats.packets,
           stats.wall_ms, stats.timing_errors, stats.qpc_rate(),
           stats.silent_packets, stats.silent_runs, stats.first_silent, stats.silent_end,
           stats.quiet_prefix, stats.quiet_run, stats.longest_quiet_at,
           stats.cycles[0], stats.cycles[1], left.first, right.first, left.last, right.last,
           left.long_periods, right.long_periods, left.max_period, right.max_period,
           left.max_at, right.max_at, left.regular_millihz(), right.regular_millihz(),
           stats.hz(0), stats.hz(1), stats.gaps, complete);
    return result;
}

int wmain(int argc, wchar_t **argv) {
    const bool open = argc == 2 && wcscmp(argv[1], L"launch") == 0;
    const bool tone = argc == 5 && wcscmp(argv[4], L"signal") == 0;
    if (!open && !(argc == 5 && wcscmp(argv[1], L"capture") == 0
                   && (tone || wcscmp(argv[4], L"silence") == 0)))
        return reject("usage");
    wchar_t image[MAX_PATH];
    auto length = GetModuleFileNameW(nullptr, image, MAX_PATH);
    if (!length || length >= MAX_PATH || !local_path(image)) return reject("kit_path");
    auto directory = std::filesystem::path(image).parent_path().wstring();
    auto exe = directory + L"\\NiconicoDesktopV-GUI.exe", clip = directory + L"\\tone.mp4";
    // Keep exact checked files read-only for the duration of each command.
    Handle app_file{CreateFileW(exe.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                                OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr)};
    Handle clip_file{CreateFileW(clip.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                                 OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr)};
    if (!app_file || !clip_file || !verified(exe, APP_HASH) || !verified(clip, TONE_HASH))
        return reject("kit_hash");
    if (open) return launch(directory, exe, clip);
    auto pid = decimal(argv[2]);
    if (!pid || pid > MAXDWORD) return reject("pid");
    return measure(exe, static_cast<DWORD>(pid), decimal(argv[3]), tone);
}
