/* Test the real child launcher and overlapped reader with synthetic bytes. */
#include "../../../modules/playback/native/ffmpeg_child.h"
#include <stdio.h>

enum { bulk_count = 2 * NICO_FFMPEG_PIPE_CHUNK + 19 };

static int produce(wchar_t tag) {
    if (tag == L'i') {
        Sleep(15000);
        return 7;
    }
    unsigned char data[bulk_count];
    for (int i = 0; i < bulk_count; ++i) data[i] = (unsigned char)(tag + i % 251);
    HANDLE pipe = GetStdHandle(STD_OUTPUT_HANDLE);
    DWORD written;
    if (!WriteFile(pipe, data, 1, &written, NULL) || written != 1) return 2;
    Sleep(25);
    if (!WriteFile(pipe, data + 1, bulk_count - 1, &written, NULL) || written != bulk_count - 1)
        return 3;
    if (!CloseHandle(pipe)) return 4;
    HANDLE diagnostics = GetStdHandle(STD_ERROR_HANDLE);
    if (!WriteFile(diagnostics, "device", 6, &written, NULL) || written != 6) return 5;
    Sleep(25);
    return 0;
}

static int spawn_child(NicoFfmpegChild *child, wchar_t tag) {
    wchar_t exe[MAX_PATH], cmd[MAX_PATH + 8];
    DWORD len = GetModuleFileNameW(NULL, exe, ARRAYSIZE(exe));
    if (!len || len >= ARRAYSIZE(exe)) return 0;
    if (swprintf(cmd, ARRAYSIZE(cmd), L"\"%ls\" %lc", exe, tag) < 0) return 0;
    return nico_ffmpeg_start(child, exe, cmd, NULL, NULL, 1, tag == L'z');
}

static int consume(wchar_t tag) {
    NicoFfmpegChild child;
    if (!spawn_child(&child, tag)) return 10;
    int total = 0, chunks = 0, error = 0;
    BOOL short_read = FALSE;
    ULONGLONG deadline = GetTickCount64() + 2500;
    for (;;) {
        int got = nico_ffmpeg_read_wait(&child, 10);
        if (got == NICO_FFMPEG_PIPE_EOF) break;
        if (got < 0 || total + got > bulk_count || GetTickCount64() >= deadline) {
            error = 11;
            break;
        }
        if (!got) continue;
        ++chunks;
        if (got < NICO_FFMPEG_PIPE_CHUNK) short_read = TRUE;
        unsigned char *data = nico_ffmpeg_read_buffer(&child);
        for (int i = 0; i < got; ++i) {
            if (data[i] != (unsigned char)(tag + (total + i) % 251)) {
                error = 12;
                break;
            }
        }
        if (error) break;
        total += got;
    }
    if (!error && (total != bulk_count || chunks < 3 || !short_read)) error = 13;
    if (!error && (nico_ffmpeg_wait_exit(&child, 1000) != 0 || !nico_ffmpeg_success(&child)))
        error = 14;
    if (!error && tag == L'z') {
        unsigned char marker[8] = {0};
        if (nico_ffmpeg_read_diagnostics(&child, marker, sizeof(marker)) != 6
                || memcmp(marker, "device", 6)) error = 15;
    }
    nico_ffmpeg_end(&child);
    return error;
}

static int cancel_pending(void) {
    NicoFfmpegChild child;
    HANDLE observed = NULL, self = GetCurrentProcess();
    if (!spawn_child(&child, L'i')) return 20;
    BOOL duplicate = DuplicateHandle(self, child.process, self, &observed, SYNCHRONIZE, FALSE, 0);
    int read_result = nico_ffmpeg_read_wait(&child, 10);
    BOOL pending = child.read_pending;
    ULONGLONG start = GetTickCount64();
    nico_ffmpeg_end(&child);
    BOOL exited = observed && WaitForSingleObject(observed, 0) == WAIT_OBJECT_0;
    nico_ffmpeg_close_handle(observed);
    if (!duplicate || read_result != 0 || !pending || !exited || GetTickCount64() - start > 2500)
        return 21;
    return 0;
}

int wmain(int argc, wchar_t **argv) {
    if (argc == 2) return produce(argv[1][0]);
    int error = consume(L'a');
    if (!error) error = cancel_pending();
    if (!error) error = consume(L'z');
    if (error) fprintf(stderr, "event-pipe check failed (%d)\n", error);
    else puts("event-pipe checks passed: partial reads, EOF drain, pending cancel, fresh generation, separate diagnostics");
    return error;
}
