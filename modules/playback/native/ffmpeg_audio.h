#ifndef NICO_FFMPEG_AUDIO_H
#define NICO_FFMPEG_AUDIO_H
#include <windows.h>
#include <mmsystem.h>
#include <stdint.h>
#include <stdlib.h>

enum { nico_audio_buffers = 12, nico_audio_bytes = 16384 };
typedef struct {
    HWAVEOUT device;
    WAVEHDR headers[nico_audio_buffers];
    unsigned char pcm[nico_audio_buffers][nico_audio_bytes];
} NicoFfmpegAudio;

static NicoFfmpegAudio *nico_audio_open(int *error) {
    WAVEFORMATEX format = {WAVE_FORMAT_PCM, 2, 48000, 192000, 4, 16, 0};
    NicoFfmpegAudio *out = calloc(1, sizeof(*out));
    if (!out) {
        *error = MMSYSERR_NOMEM;
        return NULL;
    }
    MMRESULT result = waveOutOpen(&out->device, WAVE_MAPPER, &format, 0, 0, CALLBACK_NULL);
    if (result != MMSYSERR_NOERROR) {
        *error = (int)result;
        free(out);
        return NULL;
    }
    result = waveOutPause(out->device);
    if (result != MMSYSERR_NOERROR) {
        *error = 256 + (int)result;
        waveOutClose(out->device);
        free(out);
        return NULL;
    }
    return out;
}

static int nico_audio_pause(NicoFfmpegAudio *out, int pause) {
    return (pause ? waveOutPause(out->device) : waveOutRestart(out->device)) == MMSYSERR_NOERROR;
}

static int nico_audio_reset(NicoFfmpegAudio *out) {
    return waveOutReset(out->device) == MMSYSERR_NOERROR && nico_audio_pause(out, 1);
}

static int nico_audio_push(NicoFfmpegAudio *out, const unsigned char *pcm, int frames, int volume) {
    if (frames <= 0 || frames > nico_audio_bytes / 4 || volume < 0 || volume > 100) return -1;
    for (int i = 0; i < nico_audio_buffers; ++i) {
        WAVEHDR *h = &out->headers[i];
        if ((h->dwFlags & WHDR_PREPARED) && !(h->dwFlags & WHDR_DONE)) continue;
        if ((h->dwFlags & WHDR_PREPARED)
                && waveOutUnprepareHeader(out->device, h, sizeof(*h)) != MMSYSERR_NOERROR) return -1;
        for (int sample = 0; sample < 2 * frames; ++sample) {
            int at = 2 * sample;
            int16_t value = pcm ? (int16_t)((uint16_t)pcm[at] | ((uint16_t)pcm[at + 1] << 8)) : 0;
            uint16_t scaled = (uint16_t)((int)value * volume / 100);
            out->pcm[i][at] = (unsigned char)scaled;
            out->pcm[i][at + 1] = (unsigned char)(scaled >> 8);
        }
        h->lpData = (LPSTR)out->pcm[i];
        h->dwBufferLength = (DWORD)(frames * 4);
        h->dwFlags = 0;
        if (waveOutPrepareHeader(out->device, h, sizeof(*h)) != MMSYSERR_NOERROR) return -1;
        if (waveOutWrite(out->device, h, sizeof(*h)) != MMSYSERR_NOERROR) {
            waveOutUnprepareHeader(out->device, h, sizeof(*h));
            return -1;
        }
        return 1;
    }
    return 0;
}

static int64_t nico_audio_position(NicoFfmpegAudio *out) {
    MMTIME stamp = {0};
    stamp.wType = TIME_SAMPLES;
    if (waveOutGetPosition(out->device, &stamp, sizeof(stamp)) != MMSYSERR_NOERROR) return -1;
    if (stamp.wType == TIME_SAMPLES) return stamp.u.sample;
    if (stamp.wType == TIME_BYTES) return stamp.u.cb / 4;
    return -1;
}

static void nico_audio_end(NicoFfmpegAudio *out) {
    if (!out) return;
    waveOutReset(out->device);
    for (int i = 0; i < nico_audio_buffers; ++i)
        if (out->headers[i].dwFlags & WHDR_PREPARED)
            waveOutUnprepareHeader(out->device, &out->headers[i], sizeof(out->headers[i]));
    if (waveOutClose(out->device) == MMSYSERR_NOERROR) free(out);
}
#endif
