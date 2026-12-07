// framecap: lossless, timestamped capture of the frames one output of the NESTED test
// Hyprland commits (ext-image-copy-capture-v1 on an output image capture source), into a
// ring of buffers in memory. Used where a recording is not exact enough: rec.sh encodes
// lossy yuv420p, and grim cannot pick a frame. T5 compares the last frame the overview drew
// with the first plain frame, pixel for pixel.
//
//   framecap --output NAME --dir DIR [--ring N] [--seconds S] [--log PATH|-] [--cursor]
//
// It captures continuously: every frame the output commits is copied into the next buffer
// of a ring of N (default 12, at most 64; each buffer holds one full frame, 14.7 MB at
// 2560x1440). On SIGUSR1, SIGINT, SIGTERM or after S seconds it stops, writes the frames
// still in the ring, oldest first, to DIR/frame-<seq>.ppm (P6, 8-bit RGB, top row first) and
// the index DIR/frames.tsv, and exits 0. DIR must exist. The index has one line per frame:
//   seq pres_ns ready_ns damage_x damage_y damage_w damage_h file
// pres_ns is the frame's presentation time from the compositor (CLOCK_MONOTONIC; in the
// headless harness that is the commit, the same clock and moment as the plugin's
// "presented" line), ready_ns when the copy reached this tool, damage the box of what
// changed since the previous frame (the union of the compositor's damage rectangles).
// The cursor is not painted unless --cursor is given.
//
// Log lines: "<CLOCK_MONOTONIC ns> <event> key=value ...", events: guard, start,
// constraints (width height shm_format), frame (seq pres_ns ready_ns dt_ms damage),
// transform, failed (reason), stopped, dump (frames dir), exit.
// Exits 0 on success, 1 on errors, 2 usage, 3 refused (not the harness).
#include "common.h"

#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include "ext-image-capture-source-v1-client-protocol.h"
#include "ext-image-copy-capture-v1-client-protocol.h"

#define MAX_RING 64

static struct wl_display*                               dpy;
static struct wl_shm*                                   shm;
static struct ext_output_image_capture_source_manager_v1* srcmgr;
static struct ext_image_copy_capture_manager_v1*        capmgr;

static struct {
    struct wl_output* wo;
    uint32_t          global;
    char              name[64];
} outputs[16];

struct slot {
    struct wl_buffer* buffer;
    uint8_t*          px;
    size_t            size;
    uint64_t          seq, pres_ns, ready_ns;
    int               dx0, dy0, dx1, dy1;  // damage box (x0,y0 inclusive; x1,y1 exclusive)
    uint32_t          transform;
    bool              valid;
};

static struct slot ring[MAX_RING];
static int         nring = 12, cur;
static int         buf_w, buf_h, stride;
static uint32_t    shm_fmt = UINT32_MAX;
static int         pend_w, pend_h;
static uint32_t    pend_fmt = UINT32_MAX;
static int         pend_fmt_rank = 99;

static struct ext_image_capture_source_v1*       source;
static struct ext_image_copy_capture_session_v1* session;
static struct ext_image_copy_capture_frame_v1*   frame;  // the capture in flight
static bool                                      running = true, stopped, need_realloc;
static uint64_t                                  seq, last_pres_ns;
static struct slot                               pend;  // what the frame in flight has told so far

static const char* opt_output;
static const char* opt_dir;
static double      opt_seconds;
static bool        opt_cursor;

static void usage(void) {
    fprintf(stderr, "usage: framecap --output NAME --dir DIR [--ring N] [--seconds S] [--log PATH|-] [--cursor]\n"
                    "  runs only inside the harness (run-client.sh); SIGUSR1 ends the capture and writes the ring\n");
    exit(2);
}

// wl_shm formats with 4 bytes per pixel this tool can turn into RGB, best first.
static int fmt_rank(uint32_t f) {
    switch (f) {
        case WL_SHM_FORMAT_XRGB8888: return 0;
        case WL_SHM_FORMAT_ARGB8888: return 1;
        case WL_SHM_FORMAT_XBGR8888: return 2;
        case WL_SHM_FORMAT_ABGR8888: return 3;
        default: return 99;
    }
}

// ---- buffers -------------------------------------------------------------------------------

static void free_ring(void) {
    for (int i = 0; i < MAX_RING; i++) {
        if (ring[i].buffer)
            wl_buffer_destroy(ring[i].buffer);
        if (ring[i].px)
            munmap(ring[i].px, ring[i].size);
        memset(&ring[i], 0, sizeof ring[i]);
    }
}

static int alloc_ring(void) {
    free_ring();
    buf_w = pend_w, buf_h = pend_h, shm_fmt = pend_fmt, stride = buf_w * 4;
    size_t size = (size_t)stride * (size_t)buf_h;
    for (int i = 0; i < nring; i++) {
        int fd = memfd_create("omaspaces-framecap", MFD_CLOEXEC | MFD_ALLOW_SEALING);
        if (fd < 0)
            return -1;
        if (ftruncate(fd, (off_t)size) < 0) {
            close(fd);
            return -1;
        }
        void* p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        if (p == MAP_FAILED) {
            close(fd);
            return -1;
        }
        fcntl(fd, F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_SEAL);
        struct wl_shm_pool* pool = wl_shm_create_pool(shm, fd, (int32_t)size);
        ring[i].buffer           = wl_shm_pool_create_buffer(pool, 0, buf_w, buf_h, stride, shm_fmt);
        wl_shm_pool_destroy(pool);
        close(fd);
        ring[i].px   = p;
        ring[i].size = size;
    }
    cur = 0;
    return 0;
}

// ---- capture ---------------------------------------------------------------------------------

static void start_capture(void);

static void fr_transform(void* d, struct ext_image_copy_capture_frame_v1* f, uint32_t t) {
    UNUSED(d), UNUSED(f);
    pend.transform = t;
    if (t != WL_OUTPUT_TRANSFORM_NORMAL)
        logln("transform", "value=%u", t);
}
static void fr_damage(void* d, struct ext_image_copy_capture_frame_v1* f, int32_t x, int32_t y, int32_t w, int32_t h) {
    UNUSED(d), UNUSED(f);
    if (w <= 0 || h <= 0)
        return;
    if (pend.dx1 <= pend.dx0 || pend.dy1 <= pend.dy0) {
        pend.dx0 = x, pend.dy0 = y, pend.dx1 = x + w, pend.dy1 = y + h;
        return;
    }
    if (x < pend.dx0)
        pend.dx0 = x;
    if (y < pend.dy0)
        pend.dy0 = y;
    if (x + w > pend.dx1)
        pend.dx1 = x + w;
    if (y + h > pend.dy1)
        pend.dy1 = y + h;
}
static void fr_presentation_time(void* d, struct ext_image_copy_capture_frame_v1* f, uint32_t hi, uint32_t lo, uint32_t nsec) {
    UNUSED(d), UNUSED(f);
    uint64_t sec = ((uint64_t)hi << 32) | lo;
    pend.pres_ns = sec * 1000000000ull + nsec;
}
static void fr_ready(void* d, struct ext_image_copy_capture_frame_v1* f) {
    UNUSED(d);
    ext_image_copy_capture_frame_v1_destroy(f);
    frame             = NULL;
    struct slot* s    = &ring[cur];
    s->seq            = ++seq;
    s->pres_ns        = pend.pres_ns;
    s->ready_ns       = now_ns();
    s->dx0 = pend.dx0, s->dy0 = pend.dy0, s->dx1 = pend.dx1, s->dy1 = pend.dy1;
    s->transform      = pend.transform;
    s->valid          = true;
    double dt_ms      = last_pres_ns && s->pres_ns > last_pres_ns ? (double)(s->pres_ns - last_pres_ns) / 1e6 : 0.0;
    last_pres_ns      = s->pres_ns;
    logln("frame", "seq=%llu pres_ns=%llu ready_ns=%llu dt_ms=%.3f damage=%d,%d,%d,%d", (unsigned long long)s->seq,
          (unsigned long long)s->pres_ns, (unsigned long long)s->ready_ns, dt_ms, s->dx0, s->dy0, s->dx1 - s->dx0, s->dy1 - s->dy0);
    cur = (cur + 1) % nring;
    if (running && !stopped)
        start_capture();
}
static void fr_failed(void* d, struct ext_image_copy_capture_frame_v1* f, uint32_t reason) {
    UNUSED(d);
    ext_image_copy_capture_frame_v1_destroy(f);
    frame = NULL;
    logln("failed", "reason=%s", reason == EXT_IMAGE_COPY_CAPTURE_FRAME_V1_FAILURE_REASON_BUFFER_CONSTRAINTS ? "buffer_constraints"
                                 : reason == EXT_IMAGE_COPY_CAPTURE_FRAME_V1_FAILURE_REASON_STOPPED          ? "stopped"
                                                                                                             : "unknown");
    if (reason == EXT_IMAGE_COPY_CAPTURE_FRAME_V1_FAILURE_REASON_STOPPED)
        stopped = true;
    else if (reason == EXT_IMAGE_COPY_CAPTURE_FRAME_V1_FAILURE_REASON_BUFFER_CONSTRAINTS)
        need_realloc = true;  // new constraints and a done event follow
    else if (running)
        start_capture();
}
static const struct ext_image_copy_capture_frame_v1_listener frame_listener = {
    .transform = fr_transform, .damage = fr_damage, .presentation_time = fr_presentation_time, .ready = fr_ready, .failed = fr_failed,
};

static void start_capture(void) {
    if (frame || !session || !ring[cur].buffer || need_realloc)
        return;
    memset(&pend, 0, sizeof pend);
    frame = ext_image_copy_capture_session_v1_create_frame(session);
    ext_image_copy_capture_frame_v1_add_listener(frame, &frame_listener, NULL);
    ext_image_copy_capture_frame_v1_attach_buffer(frame, ring[cur].buffer);
    // The ring's buffers hold older frames: all of the buffer must be written again.
    ext_image_copy_capture_frame_v1_damage_buffer(frame, 0, 0, buf_w, buf_h);
    ext_image_copy_capture_frame_v1_capture(frame);
}

static void ses_buffer_size(void* d, struct ext_image_copy_capture_session_v1* s, uint32_t w, uint32_t h) {
    UNUSED(d), UNUSED(s);
    pend_w = (int)w, pend_h = (int)h;
}
static void ses_shm_format(void* d, struct ext_image_copy_capture_session_v1* s, uint32_t f) {
    UNUSED(d), UNUSED(s);
    if (fmt_rank(f) < pend_fmt_rank)
        pend_fmt = f, pend_fmt_rank = fmt_rank(f);
}
static void ses_dmabuf_device(void* d, struct ext_image_copy_capture_session_v1* s, struct wl_array* dev) {
    UNUSED(d), UNUSED(s), UNUSED(dev);
}
static void ses_dmabuf_format(void* d, struct ext_image_copy_capture_session_v1* s, uint32_t f, struct wl_array* mods) {
    UNUSED(d), UNUSED(s), UNUSED(f), UNUSED(mods);
}
static void ses_done(void* d, struct ext_image_copy_capture_session_v1* s) {
    UNUSED(d), UNUSED(s);
    logln("constraints", "width=%d height=%d shm_format=0x%x", pend_w, pend_h, pend_fmt);
    if (pend_w <= 0 || pend_h <= 0 || pend_w > 16384 || pend_h > 16384 || pend_fmt_rank == 99) {
        fprintf(stderr, "framecap: no usable buffer constraints (%dx%d, format 0x%x)\n", pend_w, pend_h, pend_fmt);
        running = false;
        return;
    }
    if (pend_w != buf_w || pend_h != buf_h || pend_fmt != shm_fmt || need_realloc) {
        if (frame) {  // a capture into an old buffer: drop it, the ring is replaced
            ext_image_copy_capture_frame_v1_destroy(frame);
            frame = NULL;
        }
        if (alloc_ring()) {
            fprintf(stderr, "framecap: cannot allocate %d buffers of %dx%d: %s\n", nring, pend_w, pend_h, strerror(errno));
            running = false;
            return;
        }
        need_realloc = false;
    }
    pend_fmt_rank = 99;  // the next round of constraints starts over
    start_capture();
}
static void ses_stopped(void* d, struct ext_image_copy_capture_session_v1* s) {
    UNUSED(d), UNUSED(s);
    logev("stopped");
    stopped = true;
}
static const struct ext_image_copy_capture_session_v1_listener session_listener = {
    .buffer_size = ses_buffer_size, .shm_format = ses_shm_format, .dmabuf_device = ses_dmabuf_device,
    .dmabuf_format = ses_dmabuf_format, .done = ses_done, .stopped = ses_stopped,
};

// ---- dump --------------------------------------------------------------------------------------

static int write_ppm(const char* path, const struct slot* s) {
    FILE* f = fopen(path, "wb");
    if (!f)
        return -1;
    fprintf(f, "P6\n%d %d\n255\n", buf_w, buf_h);
    uint8_t* row  = malloc((size_t)buf_w * 3);
    bool     bgr  = shm_fmt == WL_SHM_FORMAT_XRGB8888 || shm_fmt == WL_SHM_FORMAT_ARGB8888;  // memory order B,G,R,X
    bool     flip = s->transform == WL_OUTPUT_TRANSFORM_FLIPPED_180;                        // only a vertical flip
    int      rc   = row ? 0 : -1;
    for (int y = 0; y < buf_h && rc == 0; y++) {
        const uint8_t* src = s->px + (size_t)(flip ? buf_h - 1 - y : y) * (size_t)stride;
        for (int x = 0; x < buf_w; x++) {
            const uint8_t* p = src + (size_t)x * 4;
            row[x * 3 + 0]   = bgr ? p[2] : p[0];
            row[x * 3 + 1]   = p[1];
            row[x * 3 + 2]   = bgr ? p[0] : p[2];
        }
        if (fwrite(row, 3, (size_t)buf_w, f) != (size_t)buf_w)
            rc = -1;
    }
    free(row);
    if (fclose(f) != 0)
        rc = -1;
    return rc;
}

static int dump(void) {
    char path[4096];
    snprintf(path, sizeof path, "%s/frames.tsv", opt_dir);
    FILE* idx = fopen(path, "w");
    if (!idx) {
        fprintf(stderr, "framecap: cannot write %s: %s\n", path, strerror(errno));
        return -1;
    }
    int n = 0, rc = 0;
    for (int k = 0; k < nring; k++) {  // oldest first: cur is the next slot to be overwritten
        const struct slot* s = &ring[(cur + k) % nring];
        if (!s->valid)
            continue;
        char name[64];
        snprintf(name, sizeof name, "frame-%06llu.ppm", (unsigned long long)s->seq);
        snprintf(path, sizeof path, "%s/%s", opt_dir, name);
        if (write_ppm(path, s)) {
            fprintf(stderr, "framecap: cannot write %s\n", path);
            rc = -1;
            break;
        }
        fprintf(idx, "%llu %llu %llu %d %d %d %d %s\n", (unsigned long long)s->seq, (unsigned long long)s->pres_ns,
                (unsigned long long)s->ready_ns, s->dx0, s->dy0, s->dx1 - s->dx0, s->dy1 - s->dy0, name);
        n++;
    }
    if (fclose(idx) != 0)
        rc = -1;
    logln("dump", "frames=%d dir=%s", n, opt_dir);
    return rc;
}

// ---- registry ---------------------------------------------------------------------------------

static void out_geometry(void* d, struct wl_output* o, int32_t x, int32_t y, int32_t pw, int32_t ph, int32_t sub, const char* make,
                         const char* model, int32_t tr) {
    UNUSED(d), UNUSED(o), UNUSED(x), UNUSED(y), UNUSED(pw), UNUSED(ph), UNUSED(sub), UNUSED(make), UNUSED(model), UNUSED(tr);
}
static void out_mode(void* d, struct wl_output* o, uint32_t flags, int32_t w, int32_t h, int32_t refresh) {
    UNUSED(d), UNUSED(o), UNUSED(flags), UNUSED(w), UNUSED(h), UNUSED(refresh);
}
static void out_done(void* d, struct wl_output* o) {
    UNUSED(d), UNUSED(o);
}
static void out_scale(void* d, struct wl_output* o, int32_t f) {
    UNUSED(d), UNUSED(o), UNUSED(f);
}
static void out_name(void* d, struct wl_output* o, const char* name) {
    UNUSED(d);
    for (int i = 0; i < 16; i++)
        if (outputs[i].wo == o)
            snprintf(outputs[i].name, sizeof outputs[i].name, "%s", name);
}
static void out_description(void* d, struct wl_output* o, const char* desc) {
    UNUSED(d), UNUSED(o), UNUSED(desc);
}
static const struct wl_output_listener output_listener = {
    .geometry = out_geometry, .mode = out_mode, .done = out_done, .scale = out_scale, .name = out_name, .description = out_description,
};

static void on_global(void* data, struct wl_registry* reg, uint32_t name, const char* iface, uint32_t version) {
    UNUSED(data);
    if (!strcmp(iface, wl_shm_interface.name))
        shm = wl_registry_bind(reg, name, &wl_shm_interface, 1);
    else if (!strcmp(iface, ext_output_image_capture_source_manager_v1_interface.name))
        srcmgr = wl_registry_bind(reg, name, &ext_output_image_capture_source_manager_v1_interface, 1);
    else if (!strcmp(iface, ext_image_copy_capture_manager_v1_interface.name))
        capmgr = wl_registry_bind(reg, name, &ext_image_copy_capture_manager_v1_interface, 1);
    else if (!strcmp(iface, wl_output_interface.name) && version >= 4) {
        for (int i = 0; i < 16; i++) {
            if (outputs[i].wo)
                continue;
            outputs[i].global = name;
            outputs[i].wo     = wl_registry_bind(reg, name, &wl_output_interface, 4);
            wl_output_add_listener(outputs[i].wo, &output_listener, NULL);
            break;
        }
    }
}
static void on_global_remove(void* data, struct wl_registry* reg, uint32_t name) {
    UNUSED(data), UNUSED(reg);
    for (int i = 0; i < 16; i++)
        if (outputs[i].wo && outputs[i].global == name && !strcmp(outputs[i].name, opt_output)) {
            logln("output_removed", "output=%s", outputs[i].name);
            stopped = true;
        }
}
static const struct wl_registry_listener registry_listener = {.global = on_global, .global_remove = on_global_remove};

// ---- main ---------------------------------------------------------------------------------------

int main(int argc, char** argv) {
    const char* logpath = NULL;
    for (int i = 1; i < argc; i++) {
        const char* a = argv[i];
        if (!strcmp(a, "--output") && i + 1 < argc)
            opt_output = argv[++i];
        else if (!strcmp(a, "--dir") && i + 1 < argc)
            opt_dir = argv[++i];
        else if (!strcmp(a, "--ring") && i + 1 < argc) {
            char* end;
            long  v = strtol(argv[++i], &end, 10);
            if (*end || v < 2 || v > MAX_RING)
                usage();
            nring = (int)v;
        } else if (!strcmp(a, "--seconds") && i + 1 < argc) {
            char* end;
            opt_seconds = strtod(argv[++i], &end);
            if (*end || opt_seconds <= 0 || opt_seconds > 3600)
                usage();
        } else if (!strcmp(a, "--log") && i + 1 < argc)
            logpath = argv[++i];
        else if (!strcmp(a, "--cursor"))
            opt_cursor = true;
        else
            usage();
    }
    if (!opt_output || !opt_dir)
        usage();
    int sfd = signals_fd();
    if (sfd < 0) {
        fprintf(stderr, "framecap: setup failed\n");
        return 1;
    }
    struct harness h;
    dpy = harness_connect("framecap", &h);  // exits with 3 unless this is the nested harness instance
    log_open(logpath);
    logln("guard", "ok sig=%s wl=%s pid=%d", h.sig, h.wl, (int)h.pid);

    struct wl_registry* reg = wl_display_get_registry(dpy);
    wl_registry_add_listener(reg, &registry_listener, NULL);
    if (wl_display_roundtrip(dpy) < 0 || wl_display_roundtrip(dpy) < 0) {
        log_display_error("framecap", dpy);
        return 1;
    }
    if (!shm || !srcmgr || !capmgr) {
        fprintf(stderr, "framecap: missing %s\n", !shm ? "wl_shm" : !srcmgr ? "ext_output_image_capture_source_manager_v1" : "ext_image_copy_capture_manager_v1");
        return 1;
    }
    struct wl_output* wo = NULL;
    for (int i = 0; i < 16; i++)
        if (outputs[i].wo && !strcmp(outputs[i].name, opt_output))
            wo = outputs[i].wo;
    if (!wo) {
        fprintf(stderr, "framecap: no output named %s\n", opt_output);
        return 1;
    }
    logln("start", "output=%s ring=%d dir=%s cursor=%d", opt_output, nring, opt_dir, opt_cursor);
    source  = ext_output_image_capture_source_manager_v1_create_source(srcmgr, wo);
    session = ext_image_copy_capture_manager_v1_create_session(capmgr, source,
                                                               opt_cursor ? EXT_IMAGE_COPY_CAPTURE_MANAGER_V1_OPTIONS_PAINT_CURSORS : 0);
    ext_image_copy_capture_session_v1_add_listener(session, &session_listener, NULL);

    uint64_t deadline = opt_seconds > 0 ? now_ns() + (uint64_t)(opt_seconds * 1e9) : 0;
    int      status   = 0;
    while (running && !stopped) {
        int timeout = -1;
        if (deadline) {
            uint64_t now = now_ns();
            if (now >= deadline)
                break;
            timeout = (int)((deadline - now) / 1000000) + 1;
        }
        struct pollfd extra[1] = {{sfd, POLLIN, 0}};
        int           r        = wl_wait(dpy, extra, 1, timeout);
        if (r < 0) {
            log_display_error("framecap", dpy);
            status = 1;
            break;
        }
        if (extra[0].revents & POLLIN) {
            int sig = signals_read(sfd);
            if (sig) {
                logln("signal", "sig=%d", sig);
                running = false;
            }
        }
    }
    if (frame)
        ext_image_copy_capture_frame_v1_destroy(frame);
    frame = NULL;
    if (status == 0 && dump())
        status = 1;
    ext_image_copy_capture_session_v1_destroy(session);
    ext_image_capture_source_v1_destroy(source);
    free_ring();
    wl_display_roundtrip(dpy);
    logln("exit", "status=%d frames=%llu", status, (unsigned long long)seq);
    wl_display_disconnect(dpy);
    log_close();
    return status;
}
