// Companion to the local MP4 player only. Never accept an external PID or path.
#define NOMINMAX
#include <windows.h>
#include <mmdeviceapi.h>
#include <wrl.h>
#include <cstdio>
#include <string>
#include <fstream>
#include <cmath>
#include <filesystem>
#include "audio_stats.h"
#include "fixture_hashes.h" // generated from the exact EXE and tone.mp4 during CI

using Microsoft::WRL::ComPtr;
using std::wstring;
int capture(DWORD pid, AudioStats &stats);

static bool verified(const wstring &path, const char *expected) {
    std::ifstream file(std::filesystem::path(path), std::ios::binary);
    HCRYPTPROV provider{};
    HCRYPTHASH hash{};
    if (!file || !CryptAcquireContextW(&provider, nullptr, nullptr, PROV_RSA_AES, CRYPT_VERIFYCONTEXT))
        return false;
    bool ok = CryptCreateHash(provider, CALG_SHA_256, 0, 0, &hash);
    char data[32768];
    while (ok && file.read(data, sizeof(data)).gcount() > 0)
        ok = CryptHashData(hash, reinterpret_cast<BYTE *>(data), DWORD(file.gcount()), 0);
    BYTE bytes[32];
    DWORD size = sizeof(bytes);
    ok = ok && file.eof() && CryptGetHashParam(hash, HP_HASHVAL, bytes, &size, 0) && size == sizeof(bytes);
    if (hash) CryptDestroyHash(hash);
    CryptReleaseContext(provider, 0);
    if (!ok) return false;
    char hex[65]{};
    for (int i = 0; i < 32; ++i) sprintf_s(hex + 2*i, 3, "%02x", unsigned(bytes[i]));
    return !strcmp(hex, expected);
}

// Read-only service state. 0 means query unavailable, 1 stopped, 4 running.
static DWORD service(const wchar_t *name) {
    auto manager = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT);
    if (!manager) return 0;
    auto svc = OpenServiceW(manager, name, SERVICE_QUERY_STATUS);
    SERVICE_STATUS status{};
    if (svc) {
        if (!QueryServiceStatus(svc, &status)) status.dwCurrentState = 0;
        CloseServiceHandle(svc);
    }
    CloseServiceHandle(manager);
    return status.dwCurrentState;
}

static bool environment_unavailable() {
    DWORD audio = service(L"Audiosrv"), builder = service(L"AudioEndpointBuilder");
    ComPtr<IMMDeviceEnumerator> devices;
    ComPtr<IMMDeviceCollection> active;
    UINT count = 0;
    auto hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_INPROC_SERVER,
                               IID_PPV_ARGS(&devices));
    if (SUCCEEDED(hr)) hr = devices->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &active);
    if (SUCCEEDED(hr)) hr = active->GetCount(&count);
    printf("AudioSrv=%lu AudioEndpointBuilder=%lu render_hr=0x%08lx active_render=%d\n",
           audio, builder, (unsigned long)hr, SUCCEEDED(hr) ? int(count) : -1);
    return audio == SERVICE_STOPPED || builder == SERVICE_STOPPED || (SUCCEEDED(hr) && !count);
}

struct State {
    double position = -1;
    int ready = 0, paused = 0, seeking = 0, ended = 0, muted = 0;
    int frames = 0, audio = 0;
    double volume = .75;
    bool valid(bool pause, bool mute) const {
        return ready && !ended && !seeking && audio && position > .6 && paused == int(pause)
            && muted == int(mute) && volume == (mute ? 0.0 : .75);
    }
};

static State state(const wchar_t *trace) {
    State s;
    std::ifstream stream{std::filesystem::path(trace)};
    std::string line;
    while (std::getline(stream, line) && !stream.eof()) {
        if (line.rfind("mf-clock ", 0) == 0) {
            double duration;
            int ms;
            if (sscanf_s(line.c_str(), "mf-clock %lf %lf %d %d %d %d %d", &s.position,
                    &duration, &s.ready, &s.paused, &s.seeking, &s.ended, &ms) != 7
                    || std::abs(s.position * 1000 - ms) > 1.1) s.ready = 0;
        } else if (line.rfind("mf-frame ", 0) == 0) {
            long long pts;
            double clock;
            if (sscanf_s(line.c_str(), "mf-frame %lld %lf %d", &pts, &clock, &s.audio) == 3) ++s.frames;
        } else if (line.rfind("mf-mute ", 0) == 0) {
            sscanf_s(line.c_str(), "mf-mute %d %lf", &s.muted, &s.volume);
        }
    }
    return s;
}

static HWND player(DWORD pid) {
    HWND hwnd = nullptr;
    while ((hwnd = FindWindowExW(nullptr, hwnd, nullptr, L"Niconico Desktop V \u2022 Media Foundation"))) {
        DWORD owner = 0;
        GetWindowThreadProcessId(hwnd, &owner);
        if (owner == pid) return hwnd;
    }
    return nullptr;
}

static int exercise(PROCESS_INFORMATION &app, const wchar_t *trace, bool unavailable) {
    bool incomplete = false, mismatch = false, capture_failed = false;
    struct Phase { const char *name; int key; bool pause, mute; };
    for (const Phase p : {Phase{"play", 0, false, false}, {"pause", VK_SPACE, true, false},
                          {"resume", VK_SPACE, false, false}, {"mute", 'M', false, true},
                          {"unmute", 'M', false, false}}) {
        printf("phase=%s\n", p.name);
        if (p.key) {
            auto hwnd = player(app.dwProcessId);
            LPARAM bits = ((p.key == 'M' ? 0x32 : 0x39) << 16) | 1;
            if (!hwnd || !PostMessageW(hwnd, WM_KEYDOWN, p.key, bits)
                      || !PostMessageW(hwnd, WM_KEYUP, p.key, bits | 0xc0000000)) return 1;
        }
        const auto deadline = GetTickCount64() + (p.key ? 3000 : 12000);
        while (!state(trace).valid(p.pause, p.mute)) {
            if (GetTickCount64() >= deadline || WaitForSingleObject(app.hProcess, 40) != WAIT_TIMEOUT) {
                auto last = state(trace);
                printf("timeout clock=%.3f ready=%d pause=%d mute=%d frames=%d audio=%d window=%d\n",
                       last.position, last.ready, last.paused, last.muted, last.frames, last.audio,
                       int(player(app.dwProcessId) != nullptr));
                return 1;
            }
        }
        Sleep(400);
        auto before = state(trace);
        if (!before.valid(p.pause, p.mute)) return 1;
        AudioStats stats;
        auto start = GetTickCount64();
        if (capture_failed) puts("capture_attempt=0");
        else {
            puts("capture_attempt=1");
            capture_failed = capture(app.dwProcessId, stats) != 0;
        }
        if (capture_failed) Sleep(1200); // still check every player control on a silent host
        auto after = state(trace);
        double elapsed = (GetTickCount64() - start) * .001;
        double delta = after.position - before.position;
        printf("clock=%.3f->%.3f elapsed=%.3f paused=%d mute=%d frames=%d audio_track=%d\n",
            before.position, after.position, elapsed, after.paused, after.muted,
            after.frames - before.frames, after.audio);
        if (!after.valid(p.pause, p.mute) || !player(app.dwProcessId) ||
            (p.pause ? std::abs(delta) > .05 :
              (std::abs(delta - elapsed) > .35 || after.frames <= before.frames))) return 1;
        if (capture_failed) {
            puts("pcm=unavailable");
            incomplete = true;
            continue;
        }
        bool match = stats.matches(!p.pause && !p.mute);
        printf("pcm_frames=%u nonzero=%u peak=%u strong=%u,%u hz=%u,%u gaps=%u complete=%d match=%d\n",
            stats.frames, stats.nonzero, stats.peak, stats.strong[0], stats.strong[1],
            stats.hz(0), stats.hz(1), stats.gaps, stats.complete(), match);
        if (!stats.complete()) incomplete = true;
        else if (!match) mismatch = true;
    }
    puts("controls=verified");
    if (unavailable) return 3;
    if (mismatch) return 2;
    return incomplete ? 4 : 0;
}

static int run() {
    wchar_t file[MAX_PATH], temp[MAX_PATH], trace[MAX_PATH];
    auto len = GetModuleFileNameW(nullptr, file, MAX_PATH);
    if (!len || len >= MAX_PATH) return 1;
    wstring dir = std::filesystem::path(file).parent_path().wstring();
    auto exe = dir + L"\\NiconicoDesktopV-GUI.exe", clip = dir + L"\\tone.mp4";
    if (!verified(exe, APP_HASH) || !verified(clip, TONE_HASH)) {
        puts("kit_hash_match=0");
        return 1;
    }
    bool unavailable = environment_unavailable();
    auto n = GetTempPathW(MAX_PATH, temp);
    if (!n || n >= MAX_PATH || !GetTempFileNameW(temp, L"nva", 0, trace)) return 1;
    STARTUPINFOW startup{sizeof(STARTUPINFOW)};
    PROCESS_INFORMATION app{};
    wstring args = L"\"" + exe + L"\" --local-video \"" + clip + L"\"";
    int result = 1;
    if (SetEnvironmentVariableW(L"FONTCONFIG_PATH", dir.c_str()) &&
        SetEnvironmentVariableW(L"FONTCONFIG_FILE", (dir + L"\\fonts.conf").c_str()) &&
        SetEnvironmentVariableW(L"NICONICO_UI_FONT", (dir + L"\\NotoSansCJKjp-Regular.otf").c_str()) &&
        SetEnvironmentVariableW(L"NICO_MF_TEST_TRACE", trace) &&
        CreateProcessW(exe.c_str(), args.data(), nullptr, nullptr, FALSE, 0, nullptr,
                       dir.c_str(), &startup, &app)) {
        result = exercise(app, trace, unavailable);
        if (auto hwnd = player(app.dwProcessId)) PostMessageW(hwnd, WM_CLOSE, 0, 0);
        DWORD code = 1;
        if (WaitForSingleObject(app.hProcess, 4000) != WAIT_OBJECT_0) {
            TerminateProcess(app.hProcess, 1);
            WaitForSingleObject(app.hProcess, 2000);
            result = 1;
        } else if (!GetExitCodeProcess(app.hProcess, &code) || code) result = 1;
        CloseHandle(app.hThread);
        CloseHandle(app.hProcess);
    }
    if (!DeleteFileW(trace)) return 1;
    return result;
}

int wmain(int argc, wchar_t **) {
    if (argc != 1 || FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) return 1;
    setvbuf(stdout, nullptr, _IONBF, 0);
    int result = run();
    CoUninitialize();
    const char *labels[] = {"signal_verified", "runner_or_gui_error", "signal_mismatch",
                            "host_audio_unavailable", "capture_incomplete"};
    printf("result=%d %s\n", result, labels[result]);
    return result;
}
