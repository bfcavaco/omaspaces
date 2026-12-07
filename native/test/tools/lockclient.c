// lockclient: a minimal ext-session-lock-v1 client (no password) for the
// NESTED test Hyprland only. Locks the session, draws a solid colour and the
// number of key presses received on every output (outputs added later get a
// lock surface too), logs every keyboard event with its times, and unlocks on
// SIGUSR1 (or SIGINT/SIGTERM/SIGHUP) or after --seconds N.
//
//   lockclient [--color RRGGBB] [--seconds N] [--log PATH|-]
//
// Log lines ("<CLOCK_MONOTONIC ns> <event> key=value ..."): lock_requested,
// locked, finished, configure, kbd_enter (with the keys already held),
// kbd_leave, key (time_ms = the event's own time, lag_ms = receipt - time_ms,
// sym), mods, unlock_requested, unlocked.
// Exit status: 0 locked and unlocked, 1 never locked (finished) or error,
// 2 usage, 3 refused (not the harness).
#include "common.h"

#include <errno.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/timerfd.h>
#include <unistd.h>
#include <xkbcommon/xkbcommon.h>

#include "ext-session-lock-v1-client-protocol.h"

struct lockout {
    struct wl_output*                   wo;
    uint32_t                            global;
    char                                name[64];
    struct wl_surface*                  surf;
    struct ext_session_lock_surface_v1* ls;
    int                                 w, h;
    bool                                configured, dirty;
    struct shmbuf                       bufs[3];
};

static struct wl_display*                  dpy;
static struct wl_compositor*               compositor;
static struct wl_shm*                      shm;
static struct wl_seat*                     seat;
static struct wl_keyboard*                 keyboard;
static struct ext_session_lock_manager_v1* mgr;
static struct ext_session_lock_v1*         lock;
static struct lockout                      outs[16];

static bool     locked, finished, unlocked;
static uint64_t key_presses;
static uint32_t opt_color = 0xff601818;

static struct xkb_context* xctx;
static struct xkb_keymap*  xkeymap;
static struct xkb_state*   xstate;

static void usage(void) {
    fprintf(stderr, "usage: lockclient [--color RRGGBB] [--seconds N] [--log PATH|-]\n"
                    "  runs only inside the harness (run-client.sh); unlocks on SIGUSR1 or after --seconds\n");
    exit(2);
}

// ---- lock surfaces ----------------------------------------------------------------------

static void draw_output(struct lockout* o) {
    if (!o->configured)
        return;
    struct shmbuf* b = shmbuf_pick(shm, o->bufs, 3, o->w, o->h, false);
    o->dirty         = !b;  // all held by the compositor: retried after the next dispatch
    if (!b)
        return;
    fill_rect(b, 0, 0, b->w, b->h, opt_color);
    int dh = o->h / 10 < 16 ? 16 : o->h / 10 > 140 ? 140 : o->h / 10, nw, nh;
    number_size(dh, 4, &nw, &nh);
    draw_number(b, (o->w - nw) / 2, (o->h - nh) / 2, dh, 4, key_presses, 0xffe0e0e0, opt_color);
    wl_surface_attach(o->surf, b->buffer, 0, 0);
    wl_surface_damage_buffer(o->surf, 0, 0, INT32_MAX, INT32_MAX);
    b->busy = true;
    wl_surface_commit(o->surf);
}

static void ls_configure(void* data, struct ext_session_lock_surface_v1* ls, uint32_t serial, uint32_t w, uint32_t h) {
    struct lockout* o = data;
    logln("configure", "output=%s serial=%u width=%u height=%u", o->name, serial, w, h);
    ext_session_lock_surface_v1_ack_configure(ls, serial);
    o->w = (int)w, o->h = (int)h, o->configured = true;
    draw_output(o);  // the buffer must match the configured size exactly
}
static const struct ext_session_lock_surface_v1_listener ls_listener = {.configure = ls_configure};

static void create_lock_surface(struct lockout* o) {
    if (!lock || o->ls || !o->wo)
        return;
    o->surf = wl_compositor_create_surface(compositor);
    o->ls   = ext_session_lock_v1_get_lock_surface(lock, o->surf, o->wo);
    ext_session_lock_surface_v1_add_listener(o->ls, &ls_listener, o);
}

static void destroy_lock_surface(struct lockout* o) {
    if (o->ls)
        ext_session_lock_surface_v1_destroy(o->ls);
    if (o->surf)
        wl_surface_destroy(o->surf);
    o->ls = NULL, o->surf = NULL, o->configured = false, o->dirty = false;
    for (int i = 0; i < 3; i++)
        shmbuf_destroy(&o->bufs[i]);
}

static void lock_locked(void* data, struct ext_session_lock_v1* l) {
    UNUSED(data), UNUSED(l);
    locked = true;
    logev("locked");
}
static void lock_finished(void* data, struct ext_session_lock_v1* l) {
    UNUSED(data), UNUSED(l);
    finished = true;
    logln("finished", "was_locked=%d", locked);
}
static const struct ext_session_lock_v1_listener lock_listener = {.locked = lock_locked, .finished = lock_finished};

// ---- keyboard ---------------------------------------------------------------------------

static void sym_name(uint32_t key, char* buf, size_t n) {
    snprintf(buf, n, "?");
    if (xstate)
        xkb_keysym_get_name(xkb_state_key_get_one_sym(xstate, key + 8), buf, n);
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
}
static void kb_leave(void* d, struct wl_keyboard* k, uint32_t serial, struct wl_surface* s) {
    UNUSED(d), UNUSED(k), UNUSED(s);
    logln("kbd_leave", "serial=%u", serial);
}
static void kb_key(void* d, struct wl_keyboard* k, uint32_t serial, uint32_t time, uint32_t key, uint32_t state) {
    UNUSED(d), UNUSED(k);
    char sym[64];
    sym_name(key, sym, sizeof sym);
    logln("key", "serial=%u time_ms=%u lag_ms=%d evdev=%u state=%s sym=%s", serial, time, (int)(now_ms() - time), key,
          state == WL_KEYBOARD_KEY_STATE_PRESSED ? "pressed" : "released", sym);
    if (state == WL_KEYBOARD_KEY_STATE_PRESSED) {
        key_presses++;
        for (int i = 0; i < 16; i++)
            draw_output(&outs[i]);
    }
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

static void seat_caps(void* d, struct wl_seat* s, uint32_t caps) {
    UNUSED(d);
    if ((caps & WL_SEAT_CAPABILITY_KEYBOARD) && !keyboard) {
        keyboard = wl_seat_get_keyboard(s);
        wl_keyboard_add_listener(keyboard, &kb_listener, NULL);
    }
}
static void seat_name(void* d, struct wl_seat* s, const char* name) {
    UNUSED(d), UNUSED(s), UNUSED(name);
}
static const struct wl_seat_listener seat_listener = {.capabilities = seat_caps, .name = seat_name};

// ---- outputs and registry ---------------------------------------------------------------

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
    snprintf(((struct lockout*)d)->name, sizeof outs[0].name, "%s", name);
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
    else if (!strcmp(iface, wl_seat_interface.name) && !seat && version >= 4) {
        seat = wl_registry_bind(reg, name, &wl_seat_interface, 4);
        wl_seat_add_listener(seat, &seat_listener, NULL);
    } else if (!strcmp(iface, ext_session_lock_manager_v1_interface.name))
        mgr = wl_registry_bind(reg, name, &ext_session_lock_manager_v1_interface, 1);
    else if (!strcmp(iface, wl_output_interface.name) && version >= 4) {
        for (int i = 0; i < 16; i++) {
            struct lockout* o = &outs[i];
            if (o->wo)
                continue;
            memset(o, 0, sizeof *o);
            o->global = name;
            o->wo     = wl_registry_bind(reg, name, &wl_output_interface, 4);
            wl_output_add_listener(o->wo, &output_listener, o);
            snprintf(o->name, sizeof o->name, "output-%u", name);
            create_lock_surface(o);  // only once the lock exists (outputs added while locked)
            break;
        }
    }
}
static void on_global_remove(void* data, struct wl_registry* reg, uint32_t name) {
    UNUSED(data), UNUSED(reg);
    for (int i = 0; i < 16; i++) {
        struct lockout* o = &outs[i];
        if (!o->wo || o->global != name)
            continue;
        logln("output_removed", "output=%s", o->name);
        destroy_lock_surface(o);
        wl_output_release(o->wo);
        o->wo = NULL;
    }
}
static const struct wl_registry_listener registry_listener = {.global = on_global, .global_remove = on_global_remove};

// ---- main -------------------------------------------------------------------------------

int main(int argc, char** argv) {
    const char* logpath = NULL;
    long        seconds = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--color") && i + 1 < argc) {
            if (parse_color(argv[++i], &opt_color))
                usage();
            opt_color |= 0xff000000u;
        } else if (!strcmp(argv[i], "--seconds") && i + 1 < argc) {
            char* end;
            seconds = strtol(argv[++i], &end, 10);
            if (*end || seconds < 1 || seconds > 86400)
                usage();
        } else if (!strcmp(argv[i], "--log") && i + 1 < argc) {
            logpath = argv[++i];
        } else {
            usage();
        }
    }
    xctx = xkb_context_new(XKB_CONTEXT_NO_ENVIRONMENT_NAMES);

    int sfd = signals_fd();
    if (sfd < 0 || !xctx) {
        fprintf(stderr, "lockclient: setup failed\n");
        return 1;
    }
    struct harness h;
    dpy = harness_connect("lockclient", &h);  // exits with 3 unless this is the nested harness instance
    log_open(logpath);
    logln("guard", "ok sig=%s wl=%s pid=%d", h.sig, h.wl, (int)h.pid);

    struct wl_registry* reg = wl_display_get_registry(dpy);
    wl_registry_add_listener(reg, &registry_listener, NULL);
    if (wl_display_roundtrip(dpy) < 0 || wl_display_roundtrip(dpy) < 0) {
        log_display_error("lockclient", dpy);
        return 1;
    }
    if (!compositor || !shm || !mgr) {
        fprintf(stderr, "lockclient: missing %s\n", !compositor ? "wl_compositor v4" : !shm ? "wl_shm" : "ext_session_lock_manager_v1");
        return 1;
    }

    lock = ext_session_lock_manager_v1_lock(mgr);
    ext_session_lock_v1_add_listener(lock, &lock_listener, NULL);
    logev("lock_requested");
    for (int i = 0; i < 16; i++)
        create_lock_surface(&outs[i]);

    int tfd = timerfd_create(CLOCK_MONOTONIC, TFD_CLOEXEC | TFD_NONBLOCK);
    if (seconds > 0) {
        struct itimerspec spec = {.it_value = {.tv_sec = seconds}};
        timerfd_settime(tfd, 0, &spec, NULL);
    }

    // Run until an unlock is requested; then unlock as soon as "locked" has
    // been sent (unlocking before it is a protocol error), or destroy the
    // lock if it never arrives within 2 s.
    int      status = 0;
    bool     want_unlock = false;
    uint64_t give_up_ns  = 0;
    for (;;) {
        if (finished)
            break;
        if (want_unlock && locked)
            break;
        if (want_unlock && now_ns() >= give_up_ns)
            break;
        struct pollfd extra[2] = {{sfd, POLLIN, 0}, {tfd, POLLIN, 0}};
        int           r        = wl_wait(dpy, extra, 2, want_unlock ? 50 : -1);
        if (r < 0) {
            log_display_error("lockclient", dpy);
            return 1;
        }
        for (int i = 0; i < 16; i++)  // a buffer release may have arrived
            if (outs[i].dirty)
                draw_output(&outs[i]);
        bool request = false;
        if (extra[0].revents & POLLIN) {
            int sig = signals_read(sfd);
            if (sig) {
                logln("signal", "sig=%d", sig);
                request = true;
            }
        }
        if (extra[1].revents & POLLIN) {
            logev("timeout");
            request = true;
        }
        if (request && !want_unlock) {
            want_unlock = true;
            give_up_ns  = now_ns() + 2000000000ull;
            logln("unlock_requested", "locked=%d", locked);
        }
    }

    if (locked) {
        ext_session_lock_v1_unlock_and_destroy(lock);
        unlocked = true;
    } else {
        ext_session_lock_v1_destroy(lock);
        status = 1;
    }
    lock = NULL;
    for (int i = 0; i < 16; i++)
        destroy_lock_surface(&outs[i]);
    if (wl_display_roundtrip(dpy) < 0) {
        log_display_error("lockclient", dpy);
        status = 1;
    }
    if (unlocked)
        logln("unlocked", "key_presses=%llu", (unsigned long long)key_presses);
    else
        logln("not_locked", "finished=%d", finished);
    wl_display_disconnect(dpy);
    log_close();
    return status;
}
