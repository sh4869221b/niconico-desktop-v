#include "windows_process_capture.h"

struct SingleWindow {
    AudioStats &stats;
    bool more(ULONGLONG elapsed) const { return elapsed < 1200; }
    HRESULT prepare() { return S_OK; }
    HRESULT pump() { return S_OK; }
    void finish(unsigned elapsed) { stats.wall_ms = elapsed; }

    void consume(DWORD, UINT64, UINT64 qpc, DWORD flags, const short *samples, UINT32 count) {
        stats.packet(qpc, (flags & AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR) != 0);
        if (stats.frames && (flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY)) ++stats.gaps;
        if (flags & AUDCLNT_BUFFERFLAGS_SILENT) {
            stats.silent(count);
        } else if (samples) {
            for (UINT32 frame = 0; frame < count; ++frame)
                stats.sample(samples[2 * frame], samples[2 * frame + 1]);
        } else {
            ++stats.gaps;
        }
    }
};

int capture(DWORD pid, AudioStats &stats, HRESULT *failure = nullptr) {
    SingleWindow sink{stats};
    return process_capture(pid, sink, failure);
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
