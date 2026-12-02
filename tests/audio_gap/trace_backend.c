#define _GNU_SOURCE
#include <alsa/asoundlib.h>
#include <dlfcn.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t) ts.tv_sec * 1000000000u + ts.tv_nsec;
}

snd_pcm_sframes_t snd_pcm_writei(snd_pcm_t *pcm, const void *buffer, snd_pcm_uframes_t frames) {
    static snd_pcm_sframes_t (*writei)(snd_pcm_t *, const void *, snd_pcm_uframes_t);
    static FILE *blocks, *times;
    static uint64_t deadline;
    static unsigned int rate;
    if (!writei) {
        writei = dlsym(RTLD_NEXT, "snd_pcm_writei");
        blocks = fopen(getenv("NICO_BACKEND_PCM"), "wb");
        times = fopen(getenv("NICO_BACKEND_TIMES"), "w");
        if (!writei || !blocks || !times) abort();
        rate = strtoul(getenv("NICO_PACED_RATE"), NULL, 10);
    }
    if (rate && deadline) {
        struct timespec wait_until = { deadline / 1000000000u, deadline % 1000000000u };
        while (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &wait_until, NULL) == EINTR) {}
    }
    const uint64_t start = now_ns();
    if (rate) deadline = start + (uint64_t) frames * 1000000000u / rate;
    const snd_pcm_sframes_t result = writei(pcm, buffer, frames);
    const uint64_t end = now_ns();
    if (result > 0 && fwrite(buffer, 8, (size_t)result, blocks) != (size_t)result) abort();
    fprintf(times, "%llu %llu %lu %ld\n", (unsigned long long)start,
            (unsigned long long)end, (unsigned long)frames, (long)result);
    return result;
}
