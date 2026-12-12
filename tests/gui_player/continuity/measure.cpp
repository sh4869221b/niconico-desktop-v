// Dedicated diagnostic for the verified 5f4ccf1 kit and its own tone only.
#define NOMINMAX
#include "../windows_audio_identity.h"
#include "../../standard_vod/windows_process_capture.h"
#include "report.h"
#include "reference.h"

static constexpr char app_hash[] = "eb651b487e741c6c9a7bfdce045b0fec22d173283773c72f3dfe1a0fcf4f8873";
static constexpr char tone_hash[] = "2757b6650428aa5c60a4fa8da0b2759b83f4af0832e0f5140b39762c39b7af39";

// A control renders directly on the existing shared endpoint. Capture still
// uses VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK with only this process as target.
struct Measurement : Observation {
    bool control = false, started = false;
    ComPtr<IAudioClient> output;
    ComPtr<IAudioRenderClient> render;
    UINT32 buffer_size = 0, submitted = 0, pre_roll = 0, consumed = 0, underruns = 0;

    ~Measurement() { if (started) output->Stop(); }

    HRESULT pump() {
        if (!control) return S_OK;
        UINT32 queued;
        auto hr = output->GetCurrentPadding(&queued);
        if (FAILED(hr)) return hr;
        if (queued > buffer_size || queued > submitted) return E_UNEXPECTED;
        if (started && !queued) ++underruns;
        consumed = submitted - queued;
        UINT32 available = buffer_size - queued;
        if (!available) return S_OK;
        BYTE *buffer;
        hr = render->GetBuffer(available, &buffer);
        if (FAILED(hr)) return hr;
        auto *samples = reinterpret_cast<short *>(buffer);
        for (UINT32 i = 0; i < available; ++i)
            samples[2*i] = samples[2*i+1] = reference_sample(submitted + i);
        hr = render->ReleaseBuffer(available, 0);
        if (SUCCEEDED(hr)) submitted += available;
        return hr;
    }

    HRESULT prepare() {
        if (!control) return S_OK;
        ComPtr<IMMDeviceEnumerator> devices;
        ComPtr<IMMDevice> endpoint;
        auto hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&devices));
        if (FAILED(hr)) return hr;
        if (FAILED(hr = devices->GetDefaultAudioEndpoint(eRender, eMultimedia, &endpoint))) return hr;
        if (FAILED(hr = endpoint->Activate(__uuidof(IAudioClient), CLSCTX_INPROC_SERVER, nullptr,
                                            reinterpret_cast<void **>(output.GetAddressOf())))) return hr;
        WAVEFORMATEX stereo{WAVE_FORMAT_PCM, 2, 44100, 176400, 4, 16, 0};
        if (FAILED(hr = output->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM,
                                            2500000, 0, &stereo, nullptr))) return hr;
        if (FAILED(hr = output->GetBufferSize(&buffer_size))) return hr;
        if (FAILED(hr = output->GetService(IID_PPV_ARGS(&render)))) return hr;
        if (FAILED(hr = pump())) return hr;
        if (FAILED(hr = output->Start())) return hr;
        started = true;
        auto until = GetTickCount64() + 500;
        do {
            Sleep(10);
            if (FAILED(hr = pump())) return hr;
        } while (GetTickCount64() < until);
        pre_roll = consumed;
        return pre_roll >= 11025 ? S_OK : E_FAIL;
    }

    void consume(DWORD elapsed, UINT64 device, UINT64 qpc, DWORD flags,
                 const short *samples, UINT32 count) {
        consume_packet(elapsed, device, qpc, flags & AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR,
                       flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY,
                       flags & AUDCLNT_BUFFERFLAGS_SILENT, samples, count);
    }

    void finish(unsigned elapsed) {
        elapsed_ms = elapsed;
        if (started) {
            UINT32 queued = 0;
            if (FAILED(output->GetCurrentPadding(&queued)) || queued > submitted || !queued)
                ++underruns;
            else
                consumed = submitted - queued;
            output->Stop();
            started = false;
        }
    }
};

static int reject(const char *why) {
    printf("{\"result\":1,\"reason\":\"%s\"}\n", why);
    return 1;
}

static int observe(DWORD pid, HANDLE process, bool control) {
    auto host = host_audio();
    Measurement m;
    m.control = control;
    HRESULT hr = S_OK;
    int failed = host.unavailable() ? 1 : process_capture(pid, m, &hr);
    if (!control && WaitForSingleObject(process, 0) != WAIT_TIMEOUT) return reject("expired");
    bool reference_ok = !control || (!failed && !m.underruns && m.consumed >= m.pre_roll + Observation::target_frames);
    int result = host.unavailable() || hr == AUDCLNT_E_SERVICE_NOT_RUNNING ? 3 :
                 failed || !reference_ok ? 4 : m.verdict();
    printf("{\"result\":%d,\"control\":%d,\"pid\":%lu,\"attempted\":%d,\"hresult\":%lu,"
           "\"audio_service\":%lu,\"endpoint_builder\":%lu,\"active_render\":%d,"
           "\"reference_preroll\":%u,\"reference_consumed\":%u,\"reference_underruns\":%u,",
           result, control, pid, !host.unavailable(), (unsigned long)hr, host.audio, host.builder,
           host.active_render, m.pre_roll, m.consumed, m.underruns);
    print_observation(m);
    puts("}");
    return result;
}

static int run(int argc, wchar_t **argv) {
    if (argc == 2 && !wcscmp(argv[1], L"control"))
        return observe(GetCurrentProcessId(), GetCurrentProcess(), true);
    if (argc != 4 || wcscmp(argv[1], L"player")) return reject("usage");
    auto pid = decimal(argv[2]);
    if (!pid || pid > MAXDWORD) return reject("pid");
    wchar_t path[MAX_PATH];
    auto length = GetModuleFileNameW(nullptr, path, MAX_PATH);
    if (!length || length >= MAX_PATH || !local_path(path)) return reject("path");
    auto dir = std::filesystem::path(path).parent_path();
    auto exe = (dir / L"NiconicoDesktopV-GUI.exe").wstring();
    auto clip = (dir / L"tone.mp4").wstring();
    Handle app_file{CreateFileW(exe.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                                OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr)};
    Handle clip_file{CreateFileW(clip.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                                 OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr)};
    if (!app_file || !clip_file || !verified(exe, app_hash) || !verified(clip, tone_hash))
        return reject("kit_hash");
    Handle process{OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, DWORD(pid))};
    if (!same_player(process.value, exe, decimal(argv[3]))) return reject("process_identity");
    return observe(DWORD(pid), process.value, false);
}

int wmain(int argc, wchar_t **argv) {
    if (FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) return reject("com");
    int result = run(argc, argv);
    CoUninitialize();
    return result;
}
