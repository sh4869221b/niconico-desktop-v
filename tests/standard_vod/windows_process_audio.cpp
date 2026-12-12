/* CI-only WASAPI capture scoped to the synthetic player's process tree.
 * Print scalar counts only. No system mix, device changes or PCM files. */
#include <windows.h>
#include <audioclient.h>
#include <audioclientactivationparams.h>
#include <mmdeviceapi.h>
#include <wrl.h>
#include <cstdio>
#include <cstdlib>
#include "../gui_player/audio_stats.h"

using Microsoft::WRL::ComPtr;
using Microsoft::WRL::FtmBase;
using Microsoft::WRL::Make;
using Microsoft::WRL::RuntimeClass;
using Microsoft::WRL::RuntimeClassFlags;
using Microsoft::WRL::ClassicCom;

class Completion : public RuntimeClass<RuntimeClassFlags<ClassicCom>,
        IActivateAudioInterfaceCompletionHandler, FtmBase> {
public:
    HANDLE done = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    HRESULT result = E_PENDING;
    ComPtr<IAudioClient> client;

    ~Completion() { if (done) CloseHandle(done); }

    HRESULT STDMETHODCALLTYPE ActivateCompleted(IActivateAudioInterfaceAsyncOperation *operation) override {
        ComPtr<IUnknown> activated;
        HRESULT activation;
        auto hr = operation->GetActivateResult(&activation, &activated);
        result = FAILED(hr) ? hr : FAILED(activation) ? activation : activated.As(&client);
        SetEvent(done);
        return S_OK;
    }
};

static int unavailable(const char *stage, HRESULT hr, HRESULT *failure = nullptr) {
    if (failure) {
        *failure = hr;
        return 1;
    }
    std::printf("unverified: %s HRESULT=0x%08lx\n", stage, static_cast<unsigned long>(hr));
    return 1;
}

int capture(DWORD pid, AudioStats &stats, HRESULT *failure = nullptr) {
    auto completion = Make<Completion>();
    if (!completion || !completion->done) return unavailable("activation event", E_OUTOFMEMORY, failure);
    AUDIOCLIENT_ACTIVATION_PARAMS params{};
    params.ActivationType = AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK;
    params.ProcessLoopbackParams.TargetProcessId = pid;
    params.ProcessLoopbackParams.ProcessLoopbackMode = PROCESS_LOOPBACK_MODE_INCLUDE_TARGET_PROCESS_TREE;
    PROPVARIANT property{};
    property.vt = VT_BLOB;
    property.blob.cbSize = sizeof(params);
    property.blob.pBlobData = reinterpret_cast<BYTE *>(&params);
    ComPtr<IActivateAudioInterfaceAsyncOperation> operation;
    auto hr = ActivateAudioInterfaceAsync(VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK,
        __uuidof(IAudioClient), &property, completion.Get(), &operation);
    if (FAILED(hr)) return unavailable("process activation", hr, failure);
    if (WaitForSingleObject(completion->done, 1000) != WAIT_OBJECT_0)
        return unavailable("process activation wait", HRESULT_FROM_WIN32(ERROR_TIMEOUT), failure);
    if (FAILED(completion->result)) return unavailable("process activation result", completion->result, failure);
    auto client = completion->client;
    WAVEFORMATEX stereo{WAVE_FORMAT_PCM, 2, 44100, 176400, 4, 16, 0};
    hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK |
        AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM, 0, 0, &stereo, nullptr);
    if (FAILED(hr)) return unavailable("process capture initialization", hr, failure);
    ComPtr<IAudioCaptureClient> input;
    hr = client->GetService(IID_PPV_ARGS(&input));
    if (FAILED(hr)) return unavailable("process capture service", hr, failure);
    hr = client->Start();
    if (FAILED(hr)) return unavailable("process capture start", hr, failure);

    const auto start = GetTickCount64();
    const auto until = start + 1200;
    while (SUCCEEDED(hr) && GetTickCount64() < until) {
        UINT32 pending;
        while (GetTickCount64() < until && SUCCEEDED(hr = input->GetNextPacketSize(&pending)) && pending) {
            BYTE *buffer;
            UINT32 count;
            DWORD flags;
            UINT64 qpc = 0;
            hr = input->GetBuffer(&buffer, &count, &flags, nullptr, &qpc);
            if (FAILED(hr)) break;
            stats.packet(qpc, (flags & AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR) != 0);
            if (stats.frames && (flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY)) ++stats.gaps;
            if (flags & AUDCLNT_BUFFERFLAGS_SILENT) {
                stats.silent_frames += count;
                for (UINT32 frame = 0; frame < count; ++frame) stats.sample(0, 0);
            } else if (buffer) {
                const auto *samples = reinterpret_cast<const short *>(buffer);
                for (UINT32 frame = 0; frame < count; ++frame)
                    stats.sample(samples[2 * frame], samples[2 * frame + 1]);
            } else {
                ++stats.gaps;
            }
            hr = input->ReleaseBuffer(count);
            if (FAILED(hr)) break;
        }
        Sleep(10);
    }
    stats.wall_ms = DWORD(GetTickCount64() - start);
    client->Stop();
    if (FAILED(hr)) return unavailable("process sample retrieval", hr, failure);
    return 0;
}

#ifndef AUDIO_CHECK_RUNNER
int main(int argc, char **argv) {
    if (argc != 2) return 1;
    char *end;
    DWORD pid = std::strtoul(argv[1], &end, 10);
    if (!pid || *end) return 1;
    const auto hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (FAILED(hr)) return unavailable("COM", hr);
    AudioStats stats;
    const int result = capture(pid, stats);
    CoUninitialize();
    if (result) return result;
    std::printf("44100 Hz stereo capture_frames=%u nonzero_frames=%u peak_s16=%u\n",
        stats.frames, stats.nonzero, stats.peak);
    return stats.nonzero ? 0 : 2;
}
#endif
