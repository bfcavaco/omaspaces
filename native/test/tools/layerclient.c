// layerclient: a wlr-layer-shell client for the NESTED test Hyprland only.
// Maps one layer surface (a wallpaper, bar, dock, card or overlay stand-in,
// e.g. the QML overlay's namespace bfcavaco-omaspaces) in a solid colour,
// optionally with a moving bar and a frame counter so recordings show whether
// the layer is live.
//
//   layerclient [OPTIONS]
//     --layer background|bottom|top|overlay   (default top)
//     --namespace NAME                         (default omaspaces-test)
//     --color RRGGBB[AA]                       (default 3060a0; AA < ff: translucent)
//     --moving                                 moving bar + frame counter, redrawn on every
//                                              frame callback (otherwise drawn once)
//     --box X,Y,W,H                            a box at X,Y of the output (default: full output)
//     --edge top|bottom|left|right --thickness N   a bar along an edge
//     --exclusive N                            exclusive zone (default -1, or the thickness
//                                              with --edge)
//     --keyboard none|exclusive|on_demand      keyboard interactivity (default none)
//     --output NAME                            e.g. NESTED-2 (default: the compositor picks)
//     --seconds N                              exit after N seconds
//     --log PATH|-                             log configure/closed/map events (default stdout)
//     --log-frames                             also log every frame callback
//   SIGUSR1 unmaps (destroys) the layer surface, the next SIGUSR1 maps it again.
//   SIGINT/SIGTERM exit cleanly. Exit status 0, 1 on errors, 2 usage, 3 refused.
#include "common.h"

#include <errno.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/timerfd.h>
#include <unistd.h>

#include "wlr-layer-shell-unstable-v1-client-protocol.h"

#define NBUF 3

struct output {
    struct wl_output* wo;
    uint32_t          global;
    char              name[64];
};

static struct wl_display*           dpy;
static struct wl_compositor*        compositor;
static struct wl_shm*               shm;
static struct zwlr_layer_shell_v1*  layer_shell;
static struct output                outputs[16];
static int                          noutputs;

static struct wl_surface*           surface;
static struct zwlr_layer_surface_v1* lsurf;
static struct wl_callback*          frame_cb;
static struct shmbuf                bufs[NBUF];

static int      width, height;  // configured size
static bool     have_committed, closed_by_compositor;
static uint64_t frame_no, committed_frame;

// options
static uint32_t    opt_layer = ZWLR_LAYER_SHELL_V1_LAYER_TOP;
static const char* opt_ns    = "omaspaces-test";
static uint32_t    opt_color = 0xff3060a0;
static bool        opt_moving, opt_log_frames, opt_alpha;
static int         opt_box[4] = {-1, -1, -1, -1};
static int         opt_edge = -1, opt_thickness = 48, opt_exclusive = INT32_MIN;
static uint32_t    opt_kbd;
static const char* opt_output;
static long        opt_seconds;

static void usage(void) {
    fprintf(stderr,
            "usage: layerclient [--layer background|bottom|top|overlay] [--namespace NAME] [--color RRGGBB[AA]]\n"
            "                   [--moving] [--box X,Y,W,H | --edge top|bottom|left|right [--thickness N]]\n"
            "                   [--exclusive N] [--keyboard none|exclusive|on_demand] [--output NAME]\n"
            "                   [--seconds N] [--log PATH|-] [--log-frames]\n"
            "  runs only inside the harness (run-client.sh); SIGUSR1 toggles unmap/map\n");
    exit(2);
}

// ---- drawing ------------------------------------------------------------------------

static uint32_t contrast_color(void) {
    uint32_t r = (opt_color >> 16) & 255, g = (opt_color >> 8) & 255, b = opt_color & 255;
    return (r * 3 + g * 6 + b) / 10 > 110 ? 0xff101010 : 0xfff0f0f0;
}
static int bar_w(void) {
    return width / 64 > 8 ? width / 64 : 8;
}
static int bar_x(uint64_t f) {
    int step = width / 60 > 1 ? width / 60 : 1;  // crosses the surface in about one second
    return (int)((f * (uint64_t)step) % (uint64_t)(width > 0 ? width : 1));
}
static int digit_h(void) {
    int h = height / 8;
    return h < 16 ? 16 : h > 120 ? 120 : h;
}

static void redraw(struct shmbuf* b, uint64_t f) {
    if (!b->valid) {
        fill_rect(b, 0, 0, b->w, b->h, opt_color);
        b->valid = true;
    } else if (opt_moving) {
        fill_rect(b, bar_x(b->drawn), 0, bar_w(), b->h, opt_color);
    }
    if (opt_moving) {
        uint32_t fg = contrast_color();
        fill_rect(b, bar_x(f), 0, bar_w(), b->h, fg);
        draw_number(b, 16, 16, digit_h(), 6, f, fg, opt_color);
    }
    b->drawn = f;
}

static void request_frame(void);

static void draw_and_commit(bool full_damage) {
    struct shmbuf* b = shmbuf_pick(shm, bufs, NBUF, width, height, opt_alpha);
    if (!b) {  // all buffers held by the compositor: try again next frame
        if (opt_moving)
            request_frame();
        wl_surface_commit(surface);
        return;
    }
    redraw(b, frame_no);
    wl_surface_attach(surface, b->buffer, 0, 0);
    if (full_damage || !have_committed || !opt_moving) {
        wl_surface_damage_buffer(surface, 0, 0, INT32_MAX, INT32_MAX);
    } else {
        int nw, nh;
        number_size(digit_h(), 6, &nw, &nh);
        wl_surface_damage_buffer(surface, bar_x(committed_frame), 0, bar_w(), height);
        wl_surface_damage_buffer(surface, bar_x(frame_no), 0, bar_w(), height);
        wl_surface_damage_buffer(surface, 16, 16, nw, nh);
    }
    b->busy = true;
    if (opt_moving)
        request_frame();
    wl_surface_commit(surface);
    have_committed  = true;
    committed_frame = frame_no;
}

static void frame_done(void* data, struct wl_callback* cb, uint32_t t) {
    UNUSED(data);
    wl_callback_destroy(cb);
    frame_cb = NULL;
    frame_no++;
    if (opt_log_frames)
        logln("frame", "n=%llu cb_ms=%u", (unsigned long long)frame_no, t);
    if (surface)
        draw_and_commit(false);
}
static const struct wl_callback_listener frame_listener = {.done = frame_done};

static void request_frame(void) {
    if (frame_cb || !surface)
        return;
    frame_cb = wl_surface_frame(surface);
    wl_callback_add_listener(frame_cb, &frame_listener, NULL);
}

// ---- layer surface ---------------------------------------------------------------------

static void ls_configure(void* data, struct zwlr_layer_surface_v1* l, uint32_t serial, uint32_t w, uint32_t h) {
    UNUSED(data);
    logln("configure", "serial=%u width=%u height=%u", serial, w, h);
    zwlr_layer_surface_v1_ack_configure(l, serial);
    if (!w || !h) {
        fprintf(stderr, "layerclient: compositor sent a %ux%u configure\n", w, h);
        w = w ? w : 640, h = h ? h : 480;
    }
    bool resized = (int)w != width || (int)h != height;
    width = (int)w, height = (int)h;
    if (resized || !have_committed) {
        for (int i = 0; i < NBUF; i++)
            bufs[i].valid = false;
        draw_and_commit(true);
    } else {
        wl_surface_commit(surface);
    }
}

static void ls_closed(void* data, struct zwlr_layer_surface_v1* l) {
    UNUSED(data);
    UNUSED(l);
    logev("closed");
    closed_by_compositor = true;
}
static const struct zwlr_layer_surface_v1_listener ls_listener = {.configure = ls_configure, .closed = ls_closed};

static void map_surface(void) {
    struct wl_output* out = NULL;
    if (opt_output) {
        for (int i = 0; i < noutputs; i++)
            if (!strcmp(outputs[i].name, opt_output))
                out = outputs[i].wo;
        if (!out) {
            fprintf(stderr, "layerclient: no output named %s (have:", opt_output);
            for (int i = 0; i < noutputs; i++)
                fprintf(stderr, " %s", outputs[i].name);
            fprintf(stderr, ")\n");
            exit(1);
        }
    }
    surface = wl_compositor_create_surface(compositor);
    lsurf   = zwlr_layer_shell_v1_get_layer_surface(layer_shell, surface, out, opt_layer, opt_ns);
    zwlr_layer_surface_v1_add_listener(lsurf, &ls_listener, NULL);

    const uint32_t T = ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP, B = ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM,
                   L = ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT, R = ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT;
    int exclusive = opt_exclusive != INT32_MIN ? opt_exclusive : opt_edge >= 0 ? opt_thickness : -1;
    if (opt_box[0] >= 0) {
        zwlr_layer_surface_v1_set_anchor(lsurf, T | L);
        zwlr_layer_surface_v1_set_size(lsurf, (uint32_t)opt_box[2], (uint32_t)opt_box[3]);
        zwlr_layer_surface_v1_set_margin(lsurf, opt_box[1], 0, 0, opt_box[0]);
    } else if (opt_edge >= 0) {
        static const uint32_t anchors[4] = {T | L | R, B | L | R, L | T | B, R | T | B};
        zwlr_layer_surface_v1_set_anchor(lsurf, anchors[opt_edge]);
        if (opt_edge < 2)
            zwlr_layer_surface_v1_set_size(lsurf, 0, (uint32_t)opt_thickness);
        else
            zwlr_layer_surface_v1_set_size(lsurf, (uint32_t)opt_thickness, 0);
    } else {
        zwlr_layer_surface_v1_set_anchor(lsurf, T | B | L | R);
        zwlr_layer_surface_v1_set_size(lsurf, 0, 0);
    }
    zwlr_layer_surface_v1_set_exclusive_zone(lsurf, exclusive);
    zwlr_layer_surface_v1_set_keyboard_interactivity(lsurf, opt_kbd);
    wl_surface_commit(surface);
    have_committed = false;
    logln("map", "namespace=%s layer=%u output=%s exclusive=%d", opt_ns, opt_layer, opt_output ? opt_output : "(compositor)", exclusive);
}

static void unmap_surface(void) {
    if (frame_cb)
        wl_callback_destroy(frame_cb);
    frame_cb = NULL;
    if (lsurf)
        zwlr_layer_surface_v1_destroy(lsurf);
    if (surface)
        wl_surface_destroy(surface);
    lsurf   = NULL;
    surface = NULL;
    width = height = 0;
    for (int i = 0; i < NBUF; i++)  // the compositor may never release them now
        shmbuf_destroy(&bufs[i]);
    logev("unmap");
}

// ---- registry ---------------------------------------------------------------------------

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
    UNUSED(o);
    snprintf(((struct output*)d)->name, sizeof outputs[0].name, "%s", name);
}
static void out_description(void* d, struct wl_output* o, const char* desc) {
    UNUSED(d), UNUSED(o), UNUSED(desc);
}
static const struct wl_output_listener output_listener = {
    .geometry = out_geometry, .mode = out_mode, .done = out_done, .scale = out_scale, .name = out_name, .description = out_description,
};

static void on_global(void* data, struct wl_registry* reg, uint32_t name, const char* iface, uint32_t version) {
    UNUSED(data);
    if (!strcmp(iface, wl_compositor_interface.name) && version >= 4)
        compositor = wl_registry_bind(reg, name, &wl_compositor_interface, 4);
    else if (!strcmp(iface, wl_shm_interface.name))
        shm = wl_registry_bind(reg, name, &wl_shm_interface, 1);
    else if (!strcmp(iface, zwlr_layer_shell_v1_interface.name) && version >= 3)
        layer_shell = wl_registry_bind(reg, name, &zwlr_layer_shell_v1_interface, 3);
    else if (!strcmp(iface, wl_output_interface.name) && version >= 4 && noutputs < 16) {
        struct output* o = &outputs[noutputs++];
        o->global        = name;
        o->wo            = wl_registry_bind(reg, name, &wl_output_interface, 4);
        wl_output_add_listener(o->wo, &output_listener, o);
    }
}
static void on_global_remove(void* data, struct wl_registry* reg, uint32_t name) {
    UNUSED(data), UNUSED(reg), UNUSED(name);
}
static const struct wl_registry_listener registry_listener = {.global = on_global, .global_remove = on_global_remove};

// ---- main -------------------------------------------------------------------------------

static long parse_long(const char* s, long lo, long hi) {
    char* end;
    errno  = 0;
    long v = strtol(s, &end, 10);
    if (errno || end == s || *end || v < lo || v > hi)
        usage();
    return v;
}

int main(int argc, char** argv) {
    const char* logpath = NULL;
    for (int i = 1; i < argc; i++) {
        const char* a   = argv[i];
        const char* val = i + 1 < argc ? argv[i + 1] : NULL;
        if (!strcmp(a, "--moving")) {
            opt_moving = true;
        } else if (!strcmp(a, "--log-frames")) {
            opt_log_frames = true;
        } else if (!val) {
            usage();
        } else if (i++, !strcmp(a, "--layer")) {
            static const char* L[] = {"background", "bottom", "top", "overlay"};
            opt_layer              = 99;
            for (uint32_t k = 0; k < 4; k++)
                if (!strcmp(val, L[k]))
                    opt_layer = k;
            if (opt_layer == 99)
                usage();
        } else if (!strcmp(a, "--namespace")) {
            opt_ns = val;
        } else if (!strcmp(a, "--color")) {
            if (parse_color(val, &opt_color))
                usage();
            opt_alpha = (opt_color >> 24) != 0xff;
        } else if (!strcmp(a, "--box")) {
            if (sscanf(val, "%d,%d,%d,%d", &opt_box[0], &opt_box[1], &opt_box[2], &opt_box[3]) != 4 || opt_box[0] < 0 || opt_box[1] < 0 ||
                opt_box[2] <= 0 || opt_box[3] <= 0)
                usage();
        } else if (!strcmp(a, "--edge")) {
            static const char* E[] = {"top", "bottom", "left", "right"};
            for (int k = 0; k < 4; k++)
                if (!strcmp(val, E[k]))
                    opt_edge = k;
            if (opt_edge < 0)
                usage();
        } else if (!strcmp(a, "--thickness")) {
            opt_thickness = (int)parse_long(val, 1, 4096);
        } else if (!strcmp(a, "--exclusive")) {
            opt_exclusive = (int)parse_long(val, -1, 4096);
        } else if (!strcmp(a, "--keyboard")) {
            if (!strcmp(val, "none"))
                opt_kbd = ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE;
            else if (!strcmp(val, "exclusive"))
                opt_kbd = ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE;
            else if (!strcmp(val, "on_demand"))
                opt_kbd = ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_ON_DEMAND;
            else
                usage();
        } else if (!strcmp(a, "--output")) {
            opt_output = val;
        } else if (!strcmp(a, "--seconds")) {
            opt_seconds = parse_long(val, 1, 86400);
        } else if (!strcmp(a, "--log")) {
            logpath = val;
        } else {
            usage();
        }
    }
    if (opt_box[0] >= 0 && opt_edge >= 0)
        usage();

    int sfd = signals_fd();
    if (sfd < 0) {
        fprintf(stderr, "layerclient: signalfd failed\n");
        return 1;
    }
    struct harness h;
    dpy = harness_connect("layerclient", &h);  // exits with 3 unless this is the nested harness instance
    log_open(logpath);
    logln("guard", "ok sig=%s wl=%s pid=%d", h.sig, h.wl, (int)h.pid);

    struct wl_registry* reg = wl_display_get_registry(dpy);
    wl_registry_add_listener(reg, &registry_listener, NULL);
    if (wl_display_roundtrip(dpy) < 0 || wl_display_roundtrip(dpy) < 0) {
        log_display_error("layerclient", dpy);
        return 1;
    }
    if (!compositor || !shm || !layer_shell) {
        fprintf(stderr, "layerclient: missing %s\n", !compositor ? "wl_compositor v4" : !shm ? "wl_shm" : "zwlr_layer_shell_v1 v3");
        return 1;
    }

    int tfd = -1;
    if (opt_seconds > 0) {
        tfd                    = timerfd_create(CLOCK_MONOTONIC, TFD_CLOEXEC | TFD_NONBLOCK);
        struct itimerspec spec = {.it_value = {.tv_sec = opt_seconds}};
        timerfd_settime(tfd, 0, &spec, NULL);
    }

    map_surface();
    int status = 0;
    for (bool running = true; running && !closed_by_compositor;) {
        struct pollfd extra[2] = {{sfd, POLLIN, 0}, {tfd, POLLIN, 0}};
        int           r        = wl_wait(dpy, extra, tfd >= 0 ? 2 : 1, -1);
        if (r < 0) {
            log_display_error("layerclient", dpy);
            status = 1;
            break;
        }
        if (extra[0].revents & POLLIN) {
            int sig = signals_read(sfd);
            if (sig == SIGUSR1) {
                if (surface)
                    unmap_surface();
                else
                    map_surface();
            } else if (sig) {
                logln("signal", "sig=%d", sig);
                running = false;
            }
        }
        if (tfd >= 0 && (extra[1].revents & POLLIN)) {
            logev("timeout");
            running = false;
        }
    }
    if (status == 0) {
        unmap_surface();
        wl_display_roundtrip(dpy);
    }
    logln("exit", "status=%d frames=%llu", status, (unsigned long long)frame_no);
    wl_display_disconnect(dpy);
    log_close();
    return status;
}
