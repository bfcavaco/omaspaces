// conflog: an xdg-toplevel shm client for the NESTED test Hyprland only, that
// logs what the compositor tells it: every configure with its states
// (activated, suspended, ...), keyboard enter/leave and every key, pointer
// enter/leave/button, output enter/leave and the time of every frame
// callback. It redraws a frame counter on every frame callback, so a
// screenshot or recording shows whether it is live, and four status squares
// (top left: activated = green, suspended = red, keyboard focus = yellow,
// pointer inside = blue).
//
//   conflog [--app-id ID] [--title TEXT] [--size WxH] [--color RRGGBB]
//           [--log PATH|-] [--motion] [--no-frame-log]
//
// Log lines: "<CLOCK_MONOTONIC ns> <event> key=value ...", events: guard,
// configure (width height states=a,b,... serial), close, bounds, wm_caps,
// surface_enter/surface_leave (output), frame (n, cb_ms, dt_ms since the
// previous callback), kbd_keymap, kbd_enter (keys held), kbd_leave, key
// (time_ms, lag_ms = receipt - time_ms, evdev, state, sym), mods, kbd_repeat,
// ptr_enter, ptr_leave, button, axis, motion (with --motion).
// Binds xdg_wm_base version 6, so the compositor can send "suspended".
// Exits 0 when the compositor sends close or on SIGINT/SIGTERM; 1 on errors,
// 2 usage, 3 refused (not the harness).
#include "common.h"

#include <errno.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <xkbcommon/xkbcommon.h>

#include "xdg-shell-client-protocol.h"

#define NBUF 3

static struct wl_display*    dpy;
static struct wl_compositor* compositor;
static struct wl_shm*        shm;
static struct xdg_wm_base*   wm_base;
static struct wl_seat*       seat;
static struct wl_keyboard*   keyboard;
static struct wl_pointer*    pointer;
static uint32_t              wm_base_version;

static struct {
    struct wl_output* wo;
    uint32_t          global;
    char              name[64];
} outputs[16];

static struct wl_surface*   surface;
static struct xdg_surface*  xsurface;
static struct xdg_toplevel* toplevel;
static struct wl_callback*  frame_cb;
static struct shmbuf        bufs[NBUF];

static int      width, height, pend_w, pend_h;
static bool     configured, activated, suspended, kbd_focus, ptr_inside;
static bool     pend_activated, pend_suspended;
static uint64_t frame_no, last_frame_ns;
static bool     running = true;

static const char* opt_app_id = "conflog";
static const char* opt_title  = "conflog";
static int         opt_w = 800, opt_h = 600;
static uint32_t    opt_color = 0xff283040;
static bool        opt_motion, opt_frame_log = true;

static struct xkb_context* xctx;
static struct xkb_keymap*  xkeymap;
static struct xkb_state*   xstate;

static void usage(void) {
    fprintf(stderr, "usage: conflog [--app-id ID] [--title TEXT] [--size WxH] [--color RRGGBB] [--log PATH|-] [--motion] [--no-frame-log]\n"
                    "  runs only inside the harness (run-client.sh)\n");
    exit(2);
}

// ---- drawing ------------------------------------------------------------------------

#define SQ 48
#define SQ_GAP 8

static int digit_h(void) {
    int dh = height / 5;
    return dh < 24 ? 24 : dh > 200 ? 200 : dh;
}

static void counter_box(int* x, int* y, int* w, int* h) {
    number_size(digit_h(), 6, w, h);
    *x = (width - *w) / 2, *y = (height - *h) / 2;
}

static void redraw(struct shmbuf* b) {
    if (!b->valid) {
        fill_rect(b, 0, 0, b->w, b->h, opt_color);
        b->valid = true;
    }
    const uint32_t off = 0xff404040;
    fill_rect(b, 16 + 0 * (SQ + SQ_GAP), 16, SQ, SQ, activated ? 0xff30c040 : off);
    fill_rect(b, 16 + 1 * (SQ + SQ_GAP), 16, SQ, SQ, suspended ? 0xffe03030 : off);
    fill_rect(b, 16 + 2 * (SQ + SQ_GAP), 16, SQ, SQ, kbd_focus ? 0xffe0d030 : off);
    fill_rect(b, 16 + 3 * (SQ + SQ_GAP), 16, SQ, SQ, ptr_inside ? 0xff3080f0 : off);
    int x, y, w, h;
    counter_box(&x, &y, &w, &h);
    draw_number(b, x, y, digit_h(), 6, frame_no, 0xfff0f0f0, opt_color);
    b->drawn = frame_no;
}

static void frame_done(void* data, struct wl_callback* cb, uint32_t t);
static const struct wl_callback_listener frame_listener = {.done = frame_done};

static void request_frame(void) {
    if (frame_cb)
        return;
    frame_cb = wl_surface_frame(surface);
    wl_callback_add_listener(frame_cb, &frame_listener, NULL);
}

static void draw_and_commit(bool full_damage) {
    if (!surface)  // torn down (exit): a late kbd_leave or ptr_leave must not draw
        return;
    struct shmbuf* b = shmbuf_pick(shm, bufs, NBUF, width, height, false);
    if (b) {
        redraw(b);
        wl_surface_attach(surface, b->buffer, 0, 0);
        if (full_damage) {
            wl_surface_damage_buffer(surface, 0, 0, INT32_MAX, INT32_MAX);
        } else {
            int x, y, w, h;
            counter_box(&x, &y, &w, &h);
            wl_surface_damage_buffer(surface, x, y, w, h);
            wl_surface_damage_buffer(surface, 16, 16, 4 * (SQ + SQ_GAP), SQ);
        }
        b->busy = true;
    }
    request_frame();
    wl_surface_commit(surface);
}

static void frame_done(void* data, struct wl_callback* cb, uint32_t t) {
    UNUSED(data);
    wl_callback_destroy(cb);
    frame_cb       = NULL;
    uint64_t now   = now_ns();
    double   dt_ms = last_frame_ns ? (double)(now - last_frame_ns) / 1e6 : 0.0;
    last_frame_ns  = now;
    frame_no++;
    if (opt_frame_log)
        logln("frame", "n=%llu cb_ms=%u dt_ms=%.2f", (unsigned long long)frame_no, t, dt_ms);
    draw_and_commit(false);
}

// ---- xdg shell --------------------------------------------------------------------------

static void wm_ping(void* d, struct xdg_wm_base* b, uint32_t serial) {
    UNUSED(d);
    xdg_wm_base_pong(b, serial);
}
static const struct xdg_wm_base_listener wm_listener = {.ping = wm_ping};

static void xs_configure(void* d, struct xdg_surface* xs, uint32_t serial) {
    UNUSED(d);
    xdg_surface_ack_configure(xs, serial);
    int  w = pend_w > 0 ? pend_w : (width ? width : opt_w);
    int  h = pend_h > 0 ? pend_h : (height ? height : opt_h);
    bool resized = w != width || h != height;
    bool changed = pend_activated != activated || pend_suspended != suspended;
    width = w, height = h, activated = pend_activated, suspended = pend_suspended;
    logln("configure_ack", "serial=%u width=%d height=%d", serial, w, h);
    if (resized)
        for (int i = 0; i < NBUF; i++)
            bufs[i].valid = false;
    if (!configured || resized || changed) {
        configured = true;
        draw_and_commit(true);
    } else {
        wl_surface_commit(surface);  // applies the ack
    }
}
static const struct xdg_surface_listener xs_listener = {.configure = xs_configure};

static const char* state_name(uint32_t s) {
    switch (s) {
        case XDG_TOPLEVEL_STATE_MAXIMIZED: return "maximized";
        case XDG_TOPLEVEL_STATE_FULLSCREEN: return "fullscreen";
        case XDG_TOPLEVEL_STATE_RESIZING: return "resizing";
        case XDG_TOPLEVEL_STATE_ACTIVATED: return "activated";
        case XDG_TOPLEVEL_STATE_TILED_LEFT: return "tiled_left";
        case XDG_TOPLEVEL_STATE_TILED_RIGHT: return "tiled_right";
        case XDG_TOPLEVEL_STATE_TILED_TOP: return "tiled_top";
        case XDG_TOPLEVEL_STATE_TILED_BOTTOM: return "tiled_bottom";
        case XDG_TOPLEVEL_STATE_SUSPENDED: return "suspended";
        default: return NULL;
    }
}

static void tl_configure(void* d, struct xdg_toplevel* t, int32_t w, int32_t h, struct wl_array* states) {
    UNUSED(d), UNUSED(t);
    char      list[256] = "";
    size_t    len       = 0;
    uint32_t* s;
    pend_activated = pend_suspended = false;
    wl_array_for_each(s, states) {
        const char* n = state_name(*s);
        char        num[16];
        if (!n) {
            snprintf(num, sizeof num, "%u", *s);
            n = num;
        }
        int r = snprintf(list + len, sizeof list - len, "%s%s", len ? "," : "", n);
        if (r > 0 && (size_t)r < sizeof list - len)
            len += (size_t)r;
        pend_activated |= *s == XDG_TOPLEVEL_STATE_ACTIVATED;
        pend_suspended |= *s == XDG_TOPLEVEL_STATE_SUSPENDED;
    }
    pend_w = w, pend_h = h;
    logln("configure", "width=%d height=%d states=%s suspended=%d activated=%d", w, h, len ? list : "-", pend_suspended, pend_activated);
}
static void tl_close(void* d, struct xdg_toplevel* t) {
    UNUSED(d), UNUSED(t);
    logev("close");
    running = false;
}
static void tl_bounds(void* d, struct xdg_toplevel* t, int32_t w, int32_t h) {
    UNUSED(d), UNUSED(t);
    logln("bounds", "width=%d height=%d", w, h);
}
static void tl_caps(void* d, struct xdg_toplevel* t, struct wl_array* caps) {
    UNUSED(d), UNUSED(t);
    logln("wm_caps", "count=%zu", caps->size / sizeof(uint32_t));
}
static const struct xdg_toplevel_listener tl_listener = {
    .configure = tl_configure, .close = tl_close, .configure_bounds = tl_bounds, .wm_capabilities = tl_caps,
};

// ---- surface / outputs -----------------------------------------------------------------

static const char* output_name(struct wl_output* o) {
    for (int i = 0; i < 16; i++)
        if (outputs[i].wo == o)
            return outputs[i].name;
    return "?";
}
static void surf_enter(void* d, struct wl_surface* s, struct wl_output* o) {
    UNUSED(d), UNUSED(s);
    logln("surface_enter", "output=%s", output_name(o));
}
static void surf_leave(void* d, struct wl_surface* s, struct wl_output* o) {
    UNUSED(d), UNUSED(s);
    logln("surface_leave", "output=%s", output_name(o));
}
static const struct wl_surface_listener surf_listener = {.enter = surf_enter, .leave = surf_leave};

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

// ---- keyboard ---------------------------------------------------------------------------

static void redraw_status(void) {
    if (configured)
        draw_and_commit(false);
}

static void kb_keymap(void* d, struct wl_keyboard* k, uint32_t format, int32_t fd, uint32_t size) {
    UNUSED(d), UNUSED(k);
    logln("kbd_keymap", "format=%u size=%u", format, size);
    if (format == WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1 && size > 0) {
        char* map = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0);
        if (map != MAP_FAILED) {
            struct xkb_keymap* km = xkb_keymap_new_from_buffer(xctx, map, strnlen(map, size), XKB_KEYMAP_FORMAT_TEXT_V1, 0);
            munmap(map, size);
            if (km) {
                if (xstate)
                    xkb_state_unref(xstate);
                if (xkeymap)
                    xkb_keymap_unref(xkeymap);
                xkeymap = km;
                xstate  = xkb_state_new(km);
            }
        }
    }
    close(fd);
}
static void kb_enter(void* d, struct wl_keyboard* k, uint32_t serial, struct wl_surface* s, struct wl_array* keys) {
    UNUSED(d), UNUSED(k), UNUSED(s);
    char      list[512] = "";
    size_t    len       = 0;
    uint32_t* key;
    wl_array_for_each(key, keys) {
        int r = snprintf(list + len, sizeof list - len, "%s%u", len ? "," : "", *key);
        if (r < 0 || (size_t)r >= sizeof list - len)
            break;
        len += (size_t)r;
    }
    logln("kbd_enter", "serial=%u keys=[%s]", serial, list);
    kbd_focus = true;
    redraw_status();
}
static void kb_leave(void* d, struct wl_keyboard* k, uint32_t serial, struct wl_surface* s) {
    UNUSED(d), UNUSED(k), UNUSED(s);
    logln("kbd_leave", "serial=%u", serial);
    kbd_focus = false;
    redraw_status();
}
static void kb_key(void* d, struct wl_keyboard* k, uint32_t serial, uint32_t time, uint32_t key, uint32_t state) {
    UNUSED(d), UNUSED(k);
    char sym[64] = "?";
    if (xstate)
        xkb_keysym_get_name(xkb_state_key_get_one_sym(xstate, key + 8), sym, sizeof sym);
    logln("key", "serial=%u time_ms=%u lag_ms=%d evdev=%u state=%s sym=%s", serial, time, (int)(now_ms() - time), key,
          state == WL_KEYBOARD_KEY_STATE_PRESSED ? "pressed" : "released", sym);
}
static void kb_modifiers(void* d, struct wl_keyboard* k, uint32_t serial, uint32_t dep, uint32_t lat, uint32_t lck, uint32_t group) {
    UNUSED(d), UNUSED(k);
    if (xstate)
        xkb_state_update_mask(xstate, dep, lat, lck, 0, 0, group);
    logln("mods", "serial=%u depressed=0x%x latched=0x%x locked=0x%x group=%u", serial, dep, lat, lck, group);
}
static void kb_repeat(void* d, struct wl_keyboard* k, int32_t rate, int32_t delay) {
    UNUSED(d), UNUSED(k);
    logln("kbd_repeat", "rate=%d delay=%d", rate, delay);
}
static const struct wl_keyboard_listener kb_listener = {
    .keymap = kb_keymap, .enter = kb_enter, .leave = kb_leave, .key = kb_key, .modifiers = kb_modifiers, .repeat_info = kb_repeat,
};

// ---- pointer ----------------------------------------------------------------------------

static void p_enter(void* d, struct wl_pointer* p, uint32_t serial, struct wl_surface* s, wl_fixed_t x, wl_fixed_t y) {
    UNUSED(d), UNUSED(p), UNUSED(s);
    logln("ptr_enter", "serial=%u x=%.1f y=%.1f", serial, wl_fixed_to_double(x), wl_fixed_to_double(y));
    ptr_inside = true;
    redraw_status();
}
static void p_leave(void* d, struct wl_pointer* p, uint32_t serial, struct wl_surface* s) {
    UNUSED(d), UNUSED(p), UNUSED(s);
    logln("ptr_leave", "serial=%u", serial);
    ptr_inside = false;
    redraw_status();
}
static void p_motion(void* d, struct wl_pointer* p, uint32_t time, wl_fixed_t x, wl_fixed_t y) {
    UNUSED(d), UNUSED(p);
    if (opt_motion)
        logln("motion", "time_ms=%u x=%.1f y=%.1f", time, wl_fixed_to_double(x), wl_fixed_to_double(y));
}
static void p_button(void* d, struct wl_pointer* p, uint32_t serial, uint32_t time, uint32_t button, uint32_t state) {
    UNUSED(d), UNUSED(p);
    logln("button", "serial=%u time_ms=%u lag_ms=%d button=%u state=%s", serial, time, (int)(now_ms() - time), button,
          state == WL_POINTER_BUTTON_STATE_PRESSED ? "pressed" : "released");
}
static void p_axis(void* d, struct wl_pointer* p, uint32_t time, uint32_t axis, wl_fixed_t value) {
    UNUSED(d), UNUSED(p);
    logln("axis", "time_ms=%u axis=%u value=%.2f", time, axis, wl_fixed_to_double(value));
}
static void p_frame(void* d, struct wl_pointer* p) {
    UNUSED(d), UNUSED(p);
}
static void p_axis_source(void* d, struct wl_pointer* p, uint32_t src) {
    UNUSED(d), UNUSED(p), UNUSED(src);
}
static void p_axis_stop(void* d, struct wl_pointer* p, uint32_t time, uint32_t axis) {
    UNUSED(d), UNUSED(p), UNUSED(time), UNUSED(axis);
}
static void p_axis_discrete(void* d, struct wl_pointer* p, uint32_t axis, int32_t discrete) {
    UNUSED(d), UNUSED(p), UNUSED(axis), UNUSED(discrete);
}
static const struct wl_pointer_listener ptr_listener = {
    .enter         = p_enter,
    .leave         = p_leave,
    .motion        = p_motion,
    .button        = p_button,
    .axis          = p_axis,
    .frame         = p_frame,
    .axis_source   = p_axis_source,
    .axis_stop     = p_axis_stop,
    .axis_discrete = p_axis_discrete,
};

static void seat_caps(void* d, struct wl_seat* s, uint32_t caps) {
    UNUSED(d);
    if ((caps & WL_SEAT_CAPABILITY_KEYBOARD) && !keyboard) {
        keyboard = wl_seat_get_keyboard(s);
        wl_keyboard_add_listener(keyboard, &kb_listener, NULL);
    }
    if ((caps & WL_SEAT_CAPABILITY_POINTER) && !pointer) {
        pointer = wl_seat_get_pointer(s);
        wl_pointer_add_listener(pointer, &ptr_listener, NULL);
    }
    logln("seat", "keyboard=%d pointer=%d", !!(caps & WL_SEAT_CAPABILITY_KEYBOARD), !!(caps & WL_SEAT_CAPABILITY_POINTER));
}
static void seat_name(void* d, struct wl_seat* s, const char* name) {
    UNUSED(d), UNUSED(s), UNUSED(name);
}
static const struct wl_seat_listener seat_listener = {.capabilities = seat_caps, .name = seat_name};

// ---- registry ---------------------------------------------------------------------------

static void on_global(void* data, struct wl_registry* reg, uint32_t name, const char* iface, uint32_t version) {
    UNUSED(data);
    if (!strcmp(iface, wl_compositor_interface.name) && version >= 4)
        compositor = wl_registry_bind(reg, name, &wl_compositor_interface, 4);
    else if (!strcmp(iface, wl_shm_interface.name))
        shm = wl_registry_bind(reg, name, &wl_shm_interface, 1);
    else if (!strcmp(iface, xdg_wm_base_interface.name)) {
        wm_base_version = version < 6 ? version : 6;
        wm_base         = wl_registry_bind(reg, name, &xdg_wm_base_interface, wm_base_version);
        xdg_wm_base_add_listener(wm_base, &wm_listener, NULL);
    } else if (!strcmp(iface, wl_seat_interface.name) && !seat && version >= 5) {
        seat = wl_registry_bind(reg, name, &wl_seat_interface, 5);
        wl_seat_add_listener(seat, &seat_listener, NULL);
    } else if (!strcmp(iface, wl_output_interface.name) && version >= 4) {
        for (int i = 0; i < 16; i++) {
            if (outputs[i].wo)
                continue;
            outputs[i].global = name;
            outputs[i].wo     = wl_registry_bind(reg, name, &wl_output_interface, 4);
            snprintf(outputs[i].name, sizeof outputs[i].name, "output-%u", name);
            wl_output_add_listener(outputs[i].wo, &output_listener, NULL);
            break;
        }
    }
}
static void on_global_remove(void* data, struct wl_registry* reg, uint32_t name) {
    UNUSED(data), UNUSED(reg);
    for (int i = 0; i < 16; i++)
        if (outputs[i].wo && outputs[i].global == name) {
            logln("output_removed", "output=%s", outputs[i].name);
            wl_output_release(outputs[i].wo);
            outputs[i].wo = NULL;
        }
}
static const struct wl_registry_listener registry_listener = {.global = on_global, .global_remove = on_global_remove};

// ---- main -------------------------------------------------------------------------------

int main(int argc, char** argv) {
    const char* logpath = NULL;
    for (int i = 1; i < argc; i++) {
        const char* a = argv[i];
        if (!strcmp(a, "--motion"))
            opt_motion = true;
        else if (!strcmp(a, "--no-frame-log"))
            opt_frame_log = false;
        else if (!strcmp(a, "--app-id") && i + 1 < argc)
            opt_app_id = argv[++i];
        else if (!strcmp(a, "--title") && i + 1 < argc)
            opt_title = argv[++i];
        else if (!strcmp(a, "--size") && i + 1 < argc) {
            if (sscanf(argv[++i], "%dx%d", &opt_w, &opt_h) != 2 || opt_w < 64 || opt_h < 64 || opt_w > 8192 || opt_h > 8192)
                usage();
        } else if (!strcmp(a, "--color") && i + 1 < argc) {
            if (parse_color(argv[++i], &opt_color))
                usage();
            opt_color |= 0xff000000u;
        } else if (!strcmp(a, "--log") && i + 1 < argc)
            logpath = argv[++i];
        else
            usage();
    }
    xctx = xkb_context_new(XKB_CONTEXT_NO_ENVIRONMENT_NAMES);
    int sfd = signals_fd();
    if (sfd < 0 || !xctx) {
        fprintf(stderr, "conflog: setup failed\n");
        return 1;
    }
    struct harness h;
    dpy = harness_connect("conflog", &h);  // exits with 3 unless this is the nested harness instance
    log_open(logpath);
    logln("guard", "ok sig=%s wl=%s pid=%d", h.sig, h.wl, (int)h.pid);

    struct wl_registry* reg = wl_display_get_registry(dpy);
    wl_registry_add_listener(reg, &registry_listener, NULL);
    if (wl_display_roundtrip(dpy) < 0 || wl_display_roundtrip(dpy) < 0) {
        log_display_error("conflog", dpy);
        return 1;
    }
    if (!compositor || !shm || !wm_base) {
        fprintf(stderr, "conflog: missing %s\n", !compositor ? "wl_compositor v4" : !shm ? "wl_shm" : "xdg_wm_base");
        return 1;
    }
    logln("start", "app_id=%s xdg_wm_base_version=%u", opt_app_id, wm_base_version);

    surface = wl_compositor_create_surface(compositor);
    wl_surface_add_listener(surface, &surf_listener, NULL);
    xsurface = xdg_wm_base_get_xdg_surface(wm_base, surface);
    xdg_surface_add_listener(xsurface, &xs_listener, NULL);
    toplevel = xdg_surface_get_toplevel(xsurface);
    xdg_toplevel_add_listener(toplevel, &tl_listener, NULL);
    xdg_toplevel_set_app_id(toplevel, opt_app_id);
    xdg_toplevel_set_title(toplevel, opt_title);
    wl_surface_commit(surface);

    int status = 0;
    while (running) {
        struct pollfd extra[1] = {{sfd, POLLIN, 0}};
        int           r        = wl_wait(dpy, extra, 1, -1);
        if (r < 0) {
            log_display_error("conflog", dpy);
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
    if (status == 0) {
        // The roundtrip below still dispatches events of live objects (the compositor answers the
        // surface's destruction with wl_keyboard.leave and wl_pointer.leave, whose handlers redraw):
        // nothing may draw into the destroyed surface (that was a SIGSEGV in wl_surface_attach).
        configured = false;
        if (frame_cb)
            wl_callback_destroy(frame_cb);
        frame_cb = NULL;
        xdg_toplevel_destroy(toplevel);
        xdg_surface_destroy(xsurface);
        wl_surface_destroy(surface);
        toplevel = NULL, xsurface = NULL, surface = NULL;
        for (int i = 0; i < NBUF; i++)
            shmbuf_destroy(&bufs[i]);
        wl_display_roundtrip(dpy);
    }
    logln("exit", "status=%d frames=%llu", status, (unsigned long long)frame_no);
    wl_display_disconnect(dpy);
    log_close();
    return status;
}
