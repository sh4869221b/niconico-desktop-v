// Hosted control for the existing native playback boundary only.
// One local generated MP4 via stdin, or the local HLS fixture's port.
#include <stdio.h>
#include <io.h>
#include <fcntl.h>
#include "mf_local.h"

static BYTE source[8 * 1024 * 1024];
static BYTE pixels[640 * 360 * 4];

int main(int argc, char **argv) {
    if (argc != 2) return 1;
    wchar_t url[80];
    UINT n = 0;
    if (!strcmp(argv[1], "bytes")) {
        _setmode(_fileno(stdin), _O_BINARY);
        n = (UINT)fread(source, 1, sizeof source, stdin);
        if (!n || n == sizeof source || ferror(stdin)) return 2;
    } else {
        char *end;
        long port = strtol(argv[1], &end, 10);
        if (*end || port <= 0 || port > 65535) return 3;
        swprintf(url, ARRAYSIZE(url), L"http://127.0.0.1:%ld/master.m3u8", port);
    }
    int step;
    NicoMf *player;
    HRESULT hr = nico_mf_open(source, n, n ? NULL : url, 0.0, 0, &player, &step);
    if (FAILED(hr)) {
        fprintf(stderr, "MF open stage=%d hr=%lx\n", step, (unsigned long)hr);
        return 4;
    }
    ULONGLONG deadline = GetTickCount64() + 18000;
    NicoMfState state = {0};
    int frames = 0;
    while (GetTickCount64() < deadline) {
        MSG msg;
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        nico_mf_state(player, &state);
        if (state.error || state.ended) break;
        if (state.ready && state.video && state.width == 640 && state.height == 360) {
            LONGLONG pts;
            if (nico_mf_frame(player, pixels, 640, 360, &pts) == S_OK) frames++;
        }
        if (frames && state.position >= 0.6) break;
        Sleep(10);
    }
    nico_mf_close(player);
    printf("Native frames=%d seconds=%.3f error=%d\n", frames, state.position, state.error);
    return !frames || state.error || !(state.position >= 0.6);
}
