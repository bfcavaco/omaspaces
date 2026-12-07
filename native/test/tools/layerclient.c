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
//     --rects X,Y,W,H[:X,Y,W,H...]             transparent surface with these boxes (surface
//                                              coordinates) in --color: cards on a full-size
//                                              layer, like the shell's (with --moving, the bar
//                                              and counter go in the first box)
//     --image FILE                             a raw BGRA image of exactly the configured size
//                                              (magick in.png -depth 8 BGRA:FILE)
//     --workspaces DIR                         a per-workspace background like bfcavaco.background:
//                                              DIR/wp-<id>.bgra (else DIR/wp-0.bgra, else --color)
//                                              for the active workspace of --output, followed
//                                              through the nested instance's Socket2 events (the
//                                              sockets are checked like the Wayland one), with
//     --slide-ms N                             a horizontal slide of N ms, easeOutQuint, towards
//                                              the higher id (default 300; 0 = switch at once)
//     --input-rects X,Y,W,H[:...]|none         the input region (surface coordinates): only these
//                                              boxes take pointer input, the rest passes through,
//                                              as with the shell's masked layers (default: the
//                                              whole surface, the protocol default)
//   SIGUSR1 unmaps (destroys) the layer surface, the next SIGUSR1 maps it again.
//   SIGINT/SIGTERM exit cleanly. Exit status 0, 1 on errors, 2 usage, 3 refused.
//   Log events: guard, map, configure, closed, unmap, frame (--log-frames), s2 (a workspace or
//   monitor event arrived), ws (the active workspace of --output, asked after that event),
//   slide_start, slide_end, signal, timeout, exit. The slide's clock starts at the event's
//   arrival.
#include "common.h"

#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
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
static int         opt_rects[16][4];
static int         opt_nrects;
static int         opt_in_rects[16][4];
static int         opt_in_nrects = -1;  // -1: no input region set (whole surface)
static const char* opt_image;
static const char* opt_wsdir;
static int         opt_slide_ms = 300;

// --image / --workspaces: raw BGRA images (mmap'ed), by workspace id (0 = the general one)
struct image {
    int         id;      // workspace id, -1 = --image
    const void* px;
    size_t      size;
    bool        missing;
};
static struct image images[64];
static int          nimages;
static struct harness g_h;
static int          s2_fd = -1;
static char         s2_buf[8192];
static size_t       s2_len;
static int          ws_shown = -1, ws_from = -1, ws_to = -1;  // workspaces mode
static bool         sliding;
static uint64_t     slide_t0, slide_frames;

static void usage(void) {
    fprintf(stderr,
            "usage: layerclient [--layer background|bottom|top|overlay] [--namespace NAME] [--color RRGGBB[AA]]\n"
            "                   [--moving] [--box X,Y,W,H | --edge top|bottom|left|right [--thickness N]]\n"
            "                   [--exclusive N] [--keyboard none|exclusive|on_demand] [--output NAME]\n"
            "                   [--seconds N] [--log PATH|-] [--log-frames] [--rects X,Y,W,H[:...]]\n"
            "                   [--image FILE.bgra | --workspaces DIR [--slide-ms N]] [--input-rects X,Y,W,H[:...]|none]\n"
            "  runs only inside the harness (run-client.sh); SIGUSR1 toggles unmap/map\n");
    exit(2);
}

// ---- drawing ------------------------------------------------------------------------

static uint32_t contrast_color(void) {
    uint32_t r = (opt_color >> 16) & 255, g = (opt_color >> 8) & 255, b = opt_color & 255;
    return (r * 3 + g * 6 + b) / 10 > 110 ? 0xff101010 : 0xfff0f0f0;
}
// The box the moving bar and counter live in: the first --rects box, else the surface.
static void live_box(int* x, int* y, int* w, int* h) {
    if (opt_nrects) {
        *x = opt_rects[0][0], *y = opt_rects[0][1], *w = opt_rects[0][2], *h = opt_rects[0][3];
    } else {
        *x = 0, *y = 0, *w = width, *h = height;
    }
}
static int bar_w(void) {
    int x, y, w, h;
    live_box(&x, &y, &w, &h);
    return w / 64 > 8 ? w / 64 : 8;
}
static int bar_x(uint64_t f) {
    int x, y, w, h;
    live_box(&x, &y, &w, &h);
    int step = w / 60 > 1 ? w / 60 : 1;  // crosses the box in about one second
    return x + (int)((f * (uint64_t)step) % (uint64_t)(w > 0 ? w : 1));
}
static int digit_h(void) {
    int x, y, w, h;
    live_box(&x, &y, &w, &h);
    int d = h / 8;
    return d < 16 ? 16 : d > 120 ? 120 : d;
}

// ---- raw images (--image, --workspaces) ---------------------------------------------

static const struct image* image_for(int id) {
    for (int i = 0; i < nimages; i++)
        if (images[i].id == id)
            return images[i].missing ? NULL : &images[i];
    if (nimages >= (int)(sizeof images / sizeof images[0]))
        return NULL;
    struct image* im = &images[nimages++];
    memset(im, 0, sizeof *im);
    im->id = id;
    char path[4096];
    if (id < 0)
        snprintf(path, sizeof path, "%s", opt_image);
    else
        snprintf(path, sizeof path, "%s/wp-%d.bgra", opt_wsdir, id);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) || st.st_size <= 0) {
        if (fd >= 0)
            close(fd);
        im->missing = true;
        return NULL;
    }
    void* p = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (p == MAP_FAILED) {
        im->missing = true;
        return NULL;
    }
    im->px = p, im->size = (size_t)st.st_size;
    logln("image", "id=%d path=%s bytes=%zu", id, path, im->size);
    return im;
}

// The picture of workspace id: its own, else the general one (0), else NULL (--color).
static const uint32_t* ws_pixels(int id) {
    const struct image* im = image_for(id);
    if (!im && id != 0)
        im = image_for(0);
    if (!im && opt_image)
        im = image_for(-1);
    if (!im || im->size != (size_t)width * (size_t)height * 4)
        return NULL;
    return im->px;
}

static void copy_row(uint32_t* dst, const uint32_t* src, int n) {
    if (src)
        memcpy(dst, src, (size_t)n * 4);
    else
        for (int i = 0; i < n; i++)
            dst[i] = opt_color | 0xff000000u;
}

// Ease of bfcavaco.background's slide: Hyprland's easeOutQuint, bezier (0.23, 1, 0.32, 1).
static double ease_out_quint(double x) {
    if (x <= 0)
        return 0;
    if (x >= 1)
        return 1;
    const double x1 = 0.23, y1 = 1, x2 = 0.32, y2 = 1;
    double       lo = 0, hi = 1, t = x;
    for (int i = 0; i < 40; i++) {  // invert x(t) by bisection
        t        = (lo + hi) / 2;
        double u = 1 - t, xt = 3 * x1 * u * u * t + 3 * x2 * u * t * t + t * t * t;
        if (xt < x)
            lo = t;
        else
            hi = t;
    }
    double u = 1 - t;
    return 3 * y1 * u * u * t + 3 * y2 * u * t * t + t * t * t;
}

// One frame of the background: the shown workspace, or the slide between two.
static void draw_background(struct shmbuf* b) {
    const int W = b->w, H = b->h, sw = b->stride / 4;
    if (!sliding) {
        const uint32_t* px = ws_pixels(opt_wsdir ? ws_shown : -1);
        for (int y = 0; y < H; y++)
            copy_row(b->px + (size_t)y * (size_t)sw, px ? px + (size_t)y * (size_t)W : NULL, W);
        return;
    }
    double p = opt_slide_ms > 0 ? (double)(now_ns() - slide_t0) / (opt_slide_ms * 1e6) : 1;
    int    off = (int)lround(ease_out_quint(p) * W);
    if (off > W)
        off = W;
    const uint32_t *from = ws_pixels(ws_from), *to = ws_pixels(ws_to);
    const int       dir  = ws_to > ws_from ? 1 : -1;
    for (int y = 0; y < H; y++) {
        uint32_t*       row = b->px + (size_t)y * (size_t)sw;
        const uint32_t* fr  = from ? from + (size_t)y * (size_t)W : NULL;
        const uint32_t* tr  = to ? to + (size_t)y * (size_t)W : NULL;
        if (dir > 0) {  // the old picture leaves to the left, the new one comes in from the right
            copy_row(row, fr ? fr + off : NULL, W - off);
            copy_row(row + (W - off), tr, off);
        } else {
            copy_row(row, tr ? tr + (W - off) : NULL, off);
            copy_row(row + off, fr, W - off);
        }
    }
}

static void redraw(struct shmbuf* b, uint64_t f) {
    if (opt_image || opt_wsdir) {
        draw_background(b);
        b->drawn = f;
        return;
    }
    if (!b->valid) {
        if (opt_nrects) {
            fill_rect(b, 0, 0, b->w, b->h, 0);
            for (int i = 0; i < opt_nrects; i++)
                fill_rect(b, opt_rects[i][0], opt_rects[i][1], opt_rects[i][2], opt_rects[i][3], opt_color);
        } else {
            fill_rect(b, 0, 0, b->w, b->h, opt_color);
        }
        b->valid = true;
    } else if (opt_moving) {
        int x, y, w, h;
        live_box(&x, &y, &w, &h);
        fill_rect(b, bar_x(b->drawn), y, bar_w(), h, opt_color);
    }
    if (opt_moving) {
        int x, y, w, h;
        live_box(&x, &y, &w, &h);
        uint32_t fg = contrast_color();
        fill_rect(b, bar_x(f), y, bar_w(), h, fg);
        draw_number(b, x + 16, y + 16, digit_h(), 6, f, fg, opt_color);
    }
    b->drawn = f;
}

static void request_frame(void);

static void draw_and_commit(bool full_damage) {
    struct shmbuf* b = shmbuf_pick(shm, bufs, NBUF, width, height, opt_alpha);
    if (!b) {  // all buffers held by the compositor: try again next frame
        if (opt_moving || sliding)
            request_frame();
        wl_surface_commit(surface);
        return;
    }
    redraw(b, frame_no);
    wl_surface_attach(surface, b->buffer, 0, 0);
    if (full_damage || !have_committed || !opt_moving || opt_image || opt_wsdir) {
        wl_surface_damage_buffer(surface, 0, 0, INT32_MAX, INT32_MAX);
    } else {
        int nw, nh, x, y, w, h;
        live_box(&x, &y, &w, &h);
        number_size(digit_h(), 6, &nw, &nh);
        wl_surface_damage_buffer(surface, bar_x(committed_frame), y, bar_w(), h);
        wl_surface_damage_buffer(surface, bar_x(frame_no), y, bar_w(), h);
        wl_surface_damage_buffer(surface, x + 16, y + 16, nw, nh);
    }
    b->busy = true;
    if (opt_moving || sliding)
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
    if (sliding) {
        slide_frames++;
        if ((double)(now_ns() - slide_t0) >= opt_slide_ms * 1e6) {
            sliding  = false;
            ws_shown = ws_to;
            logln("slide_end", "ws=%d frames=%llu", ws_shown, (unsigned long long)slide_frames);
        }
    }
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

// ---- --workspaces: follow the active workspace of --output ------------------------------

// The active workspace of --output, from a Socket1 "j/monitors" request (-1 if unknown).
static int query_active_ws(void) {
    char  why[256] = "";
    char* r        = harness_hypr_request(&g_h, "j/monitors", why, sizeof why);
    if (!r) {
        logln("ipc_error", "why=\"%s\"", why);
        return -1;
    }
    int   id = -1;
    char* p  = r;
    while ((p = strstr(p, "\"name\":"))) {
        p += 7;
        while (*p == ' ')
            p++;
        size_t n = strlen(opt_output);
        if (*p == '"' && !strncmp(p + 1, opt_output, n) && p[1 + n] == '"') {
            char* a = strstr(p, "\"activeWorkspace\"");
            char* i = a ? strstr(a, "\"id\":") : NULL;
            if (i)
                id = atoi(i + 5);
            break;
        }
    }
    free(r);
    return id;
}

// rx_ns: when the event that set this off arrived (0: now). The slide's clock starts there, as
// a client that animates from the event would, so the Socket1 query below costs it no time.
static void ws_sync(const char* event, uint64_t rx_ns) {
    int id = query_active_ws();
    if (id < 0)
        return;
    int target = sliding ? ws_to : ws_shown;
    if (id == target)
        return;
    logln("ws", "output=%s active=%d was=%d event=%s", opt_output, id, target, event);
    if (ws_shown < 0 || opt_slide_ms <= 0 || !surface || !width) {
        ws_shown = id;
        sliding  = false;
        if (surface && width)
            draw_and_commit(true);
        return;
    }
    ws_from      = target;
    ws_to        = id;
    slide_t0     = rx_ns ? rx_ns : now_ns();
    slide_frames = 0;
    sliding      = true;
    logln("slide_start", "from=%d to=%d dir=%d ms=%d", ws_from, ws_to, ws_to > ws_from ? 1 : -1, opt_slide_ms);
    draw_and_commit(true);
}

// Reads the Socket2 events; any workspace or monitor event makes us look again.
static int s2_read(void) {
    const uint64_t rx = now_ns();
    ssize_t        r  = read(s2_fd, s2_buf + s2_len, sizeof s2_buf - 1 - s2_len);
    if (r < 0 && (errno == EAGAIN || errno == EINTR))
        return 0;
    if (r <= 0)
        return -1;
    s2_len += (size_t)r;
    s2_buf[s2_len] = 0;
    char  first[64] = "";
    char* line      = s2_buf;
    char* nl;
    while ((nl = strchr(line, '\n'))) {
        *nl = 0;
        if (!*first && (!strncmp(line, "workspace", 9) || !strncmp(line, "focusedmon", 10) || !strncmp(line, "moveworkspace", 13) ||
                        !strncmp(line, "monitor", 7) || !strncmp(line, "destroyworkspace", 16) || !strncmp(line, "createworkspace", 15)))
            snprintf(first, sizeof first, "%.*s", (int)strcspn(line, ">"), line);
        line = nl + 1;
    }
    s2_len = strlen(line);
    memmove(s2_buf, line, s2_len + 1);
    if (s2_len >= sizeof s2_buf - 2)  // a line longer than the buffer: drop it
        s2_len = 0;
    if (*first) {
        logln("s2", "event=%s rx_ns=%llu", first, (unsigned long long)rx);
        ws_sync(first, rx);
    }
    return 0;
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
    if (opt_wsdir && ws_shown < 0) {
        ws_shown = query_active_ws();
        logln("ws", "output=%s active=%d was=-1 event=start", opt_output, ws_shown);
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
    if (opt_in_nrects >= 0) {
        struct wl_region* rg = wl_compositor_create_region(compositor);
        for (int i = 0; i < opt_in_nrects; i++)
            wl_region_add(rg, opt_in_rects[i][0], opt_in_rects[i][1], opt_in_rects[i][2], opt_in_rects[i][3]);
        wl_surface_set_input_region(surface, rg);
        wl_region_destroy(rg);
    }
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
    if (sliding)
        ws_shown = ws_to;
    sliding = false;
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
        } else if (!strcmp(a, "--rects")) {
            const char* p = val;
            while (*p && opt_nrects < 16) {
                int* r = opt_rects[opt_nrects];
                int  n = 0;
                if (sscanf(p, "%d,%d,%d,%d%n", &r[0], &r[1], &r[2], &r[3], &n) != 4 || r[2] <= 0 || r[3] <= 0)
                    usage();
                opt_nrects++;
                p += n;
                if (*p == ':')
                    p++;
                else if (*p)
                    usage();
            }
            opt_alpha = true;
        } else if (!strcmp(a, "--input-rects")) {
            opt_in_nrects = 0;
            const char* p = !strcmp(val, "none") ? "" : val;
            while (*p && opt_in_nrects < 16) {
                int* r = opt_in_rects[opt_in_nrects];
                int  n = 0;
                if (sscanf(p, "%d,%d,%d,%d%n", &r[0], &r[1], &r[2], &r[3], &n) != 4 || r[2] <= 0 || r[3] <= 0)
                    usage();
                opt_in_nrects++;
                p += n;
                if (*p == ':')
                    p++;
                else if (*p)
                    usage();
            }
        } else if (!strcmp(a, "--image")) {
            opt_image = val;
        } else if (!strcmp(a, "--workspaces")) {
            opt_wsdir = val;
        } else if (!strcmp(a, "--slide-ms")) {
            opt_slide_ms = (int)parse_long(val, 0, 10000);
        } else {
            usage();
        }
    }
    if (opt_box[0] >= 0 && opt_edge >= 0)
        usage();
    if ((opt_image || opt_wsdir) && (opt_moving || opt_nrects))
        usage();
    if (opt_wsdir && !opt_output) {
        fprintf(stderr, "layerclient: --workspaces needs --output\n");
        usage();
    }
    if (opt_image || opt_wsdir)
        opt_alpha = false;

    int sfd = signals_fd();
    if (sfd < 0) {
        fprintf(stderr, "layerclient: signalfd failed\n");
        return 1;
    }
    dpy = harness_connect("layerclient", &g_h);  // exits with 3 unless this is the nested harness instance
    log_open(logpath);
    logln("guard", "ok sig=%s wl=%s pid=%d", g_h.sig, g_h.wl, (int)g_h.pid);
    if (opt_wsdir) {
        char why[256] = "";
        s2_fd         = harness_hypr_socket(&g_h, ".socket2.sock", why, sizeof why);
        if (s2_fd < 0) {
            fprintf(stderr, "layerclient: REFUSING: Socket2: %s\n", why);
            return 3;
        }
        fcntl(s2_fd, F_SETFL, fcntl(s2_fd, F_GETFL) | O_NONBLOCK);
        logln("socket2", "ok");
    }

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
        struct pollfd extra[3] = {{sfd, POLLIN, 0}, {tfd, POLLIN, 0}, {s2_fd, POLLIN, 0}};
        int           r        = wl_wait(dpy, extra, s2_fd >= 0 ? 3 : tfd >= 0 ? 2 : 1, -1);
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
        if (s2_fd >= 0 && (extra[2].revents & (POLLIN | POLLHUP | POLLERR)) && s2_read() < 0) {
            logev("socket2_closed");
            close(s2_fd);
            s2_fd = -1;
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
