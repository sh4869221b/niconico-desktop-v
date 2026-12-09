// Linux test interposer for the pinned player's direct X11/EGL calls.
#define _GNU_SOURCE
#include <EGL/egl.h>
#include <X11/Xlib.h>
#include <dlfcn.h>
#include <errno.h>
#include <inttypes.h>
#include <link.h>
#include <poll.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

enum operation { open_display, query, pending, flush, pacing_poll, pacing_sleep, swap, hold };
static const char *const operation_name[] = {
    "x_open", "x_query", "x_pending", "x_flush", "x_poll", "sleep", "egl_swap", "hold"
};
enum { row_limit = 8192, path_limit = 4096 };
static const uint64_t ns_per_second = UINT64_C(1000000000);

struct mark {
    uint64_t wall;
    uint64_t cpu;
};

struct record {
    enum operation operation;
    struct mark begin;
    struct mark end;
    uint64_t requested_ns;
    int result;
};

static struct record rows[row_limit];
static unsigned int used, dropped, swaps;
static unsigned long hold_swap;
static pid_t thread_id;
static uintptr_t text_start, text_end;
static int x11_fd = -1;
static const char *output;
static uint64_t launched;

static Display *(*real_XOpenDisplay)(const char *);
static Status (*real_XGetWindowAttributes)(Display *, Window, XWindowAttributes *);
static int (*real_XPending)(Display *);
static int (*real_XFlush)(Display *);
static int (*real_poll)(struct pollfd *, nfds_t, int);
static int (*real_nanosleep)(const struct timespec *, struct timespec *);
static EGLBoolean (*real_eglSwapBuffers)(EGLDisplay, EGLSurface);

static uint64_t clock_ns(clockid_t id) {
    struct timespec value;
    if (clock_gettime(id, &value) != 0)
        _exit(120);
    return (uint64_t)value.tv_sec * ns_per_second + (uint64_t)value.tv_nsec;
}

static struct mark mark_now(void) {
    return (struct mark){clock_ns(CLOCK_MONOTONIC), clock_ns(CLOCK_THREAD_CPUTIME_ID)};
}

static int executable_text(struct dl_phdr_info *info, size_t size, void *unused) {
    (void)size;
    (void)unused;
    if (*info->dlpi_name)
        return 0;
    for (size_t i = 0; i < info->dlpi_phnum; ++i) {
        const ElfW(Phdr) *header = &info->dlpi_phdr[i];
        if (header->p_type == PT_LOAD && (header->p_flags & PF_X)) {
            text_start = info->dlpi_addr + header->p_vaddr;
            text_end = text_start + header->p_memsz;
            return 1;
        }
    }
    return 0;
}

static bool direct_ui_call(const void *address) {
    const uintptr_t pc = (uintptr_t)address;
    return output && pc >= text_start && pc < text_end && syscall(SYS_gettid) == thread_id;
}

static void record_call(enum operation operation, struct mark begin,
                        uint64_t requested_ns, int result) {
    if (used == row_limit) {
        ++dropped;
        return;
    }
    rows[used++] = (struct record){operation, begin, mark_now(), requested_ns, result};
}

__attribute__((constructor)) static void init_probe(void) {
    // This module is inherited by stdbuf and xdotool. Select only the app binary.
    char exe[path_limit];
    const ssize_t length = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
    const char *expected = getenv("NICO_NATIVE_TIMING_EXE");
    if (length < 0 || !expected)
        return;
    exe[length] = '\0';
    if (strcmp(exe, expected) != 0)
        return;

    output = getenv("NICO_NATIVE_TIMING_OUTPUT");
    if (!output || !*output)
        _exit(121);
    const char *hold_at = getenv("NICO_NATIVE_TIMING_HOLD_SWAP");
    if (hold_at)
        hold_swap = strtoul(hold_at, NULL, 10);
    thread_id = (pid_t)syscall(SYS_gettid);
    dl_iterate_phdr(executable_text, NULL);
    if (!text_start)
        _exit(122);
    launched = clock_ns(CLOCK_MONOTONIC);
}

__attribute__((destructor)) static void dump_probe(void) {
    if (!output)
        return;
    FILE *file = fopen(output, "wx");
    if (!file)
        _exit(123);
    fprintf(file, "native-frame-v1\t%u\t%u\t%ld\t%" PRIu64 "\n", used, dropped, (long)thread_id, launched);
    for (unsigned int i = 0; i < used; ++i) {
        const struct record *r = &rows[i];
        fprintf(file, "%s\t%" PRIu64 "\t%" PRIu64 "\t%" PRIu64 "\t%" PRIu64 "\t%" PRIu64 "\t%d\n",
                operation_name[r->operation], r->begin.wall, r->end.wall, r->begin.cpu,
                r->end.cpu, r->requested_ns, r->result);
    }
    if (ferror(file) || fclose(file) != 0)
        _exit(124);
}

// Each thread resolves its own fall-through pointer on first use. This also
// handles calls made in dependency constructors before init_probe executes.
#define RESOLVE(name)                                                        \
    static __thread __typeof__(real_##name) target;                           \
    if (!target) {                                                           \
        target = (__typeof__(target))dlsym(RTLD_NEXT, #name);                  \
        if (!target)                                                         \
            _exit(125);                                                      \
    }
#define DIRECT_UI_CALL direct_ui_call(__builtin_return_address(0))

Display *XOpenDisplay(const char *name) {
    RESOLVE(XOpenDisplay)
    if (!DIRECT_UI_CALL)
        return target(name);
    const struct mark begin = mark_now();
    Display *display = target(name);
    record_call(open_display, begin, 0, display != NULL);
    if (display)
        x11_fd = ConnectionNumber(display);
    return display;
}

Status XGetWindowAttributes(Display *display, Window window, XWindowAttributes *attributes) {
    RESOLVE(XGetWindowAttributes)
    if (!DIRECT_UI_CALL)
        return target(display, window, attributes);
    const struct mark begin = mark_now();
    const Status result = target(display, window, attributes);
    record_call(query, begin, 0, result);
    return result;
}

int XPending(Display *display) {
    RESOLVE(XPending)
    if (!DIRECT_UI_CALL)
        return target(display);
    const struct mark begin = mark_now();
    const int result = target(display);
    record_call(pending, begin, 0, result);
    return result;
}

int XFlush(Display *display) {
    RESOLVE(XFlush)
    if (!DIRECT_UI_CALL)
        return target(display);
    const struct mark begin = mark_now();
    const int result = target(display);
    record_call(flush, begin, 0, result);
    return result;
}

int poll(struct pollfd *fds, nfds_t count, int timeout) {
    RESOLVE(poll)
    if (!DIRECT_UI_CALL || count != 1 || fds[0].fd != x11_fd || fds[0].events != POLLIN ||
        timeout < 0 || timeout > 16)
        return target(fds, count, timeout);
    const struct mark begin = mark_now();
    const int result = target(fds, count, timeout);
    const int error = errno;
    record_call(pacing_poll, begin, (uint64_t)timeout * 1000000, result);
    errno = error;
    return result;
}

int nanosleep(const struct timespec *request, struct timespec *remaining) {
    RESOLVE(nanosleep)
    if (!DIRECT_UI_CALL)
        return target(request, remaining);
    const struct mark begin = mark_now();
    const int result = target(request, remaining);
    const int error = errno;
    record_call(pacing_sleep, begin, (uint64_t)request->tv_sec * ns_per_second +
                                     (uint64_t)request->tv_nsec, result);
    errno = error;
    return result;
}

EGLBoolean eglSwapBuffers(EGLDisplay display, EGLSurface surface) {
    RESOLVE(eglSwapBuffers)
    if (!DIRECT_UI_CALL)
        return target(display, surface);

    if (++swaps == hold_swap) {
        const struct mark begin = mark_now();
        struct timespec duration = {0, 60000000};
        int result;
        do {
            result = nanosleep(&duration, &duration);
        } while (result == -1 && errno == EINTR);
        record_call(hold, begin, 60000000, result);
    }
    const struct mark begin = mark_now();
    const EGLBoolean result = target(display, surface);
    record_call(swap, begin, 0, (int)result);
    return result;
}
