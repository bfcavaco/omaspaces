// vkbd: a virtual keyboard (zwp_virtual_keyboard_v1) for the NESTED test
// Hyprland only, with the standard "us" keymap and millisecond-exact timing.
//
//   vkbd [OPTIONS] STEP...
//
// Steps (run in order; times are scheduled from the start, so pauses and
// holds never drift):
//   CHORD            tap: press the keys in order, release them in reverse
//                    (e.g. alt+up, ctrl+alt+code:11, super+1, Return)
//   NUMBER           pause in milliseconds (also sleep:NUMBER)
//   key:CHORD        tap, for chords that are a bare number (key:1 taps the 1 key)
//   press:CHORD      press and keep held (e.g. press:alt)
//   release:CHORD    release (in reverse order)
//   type:TEXT        type ASCII text, adding Shift where the "us" layout needs it
//
// Key names: a-z, 0-9, Up Down Left Right, Return (enter), Escape (esc), Tab,
// Home, End, space, Delete (del), BackSpace, Prior/Next (pgup/pgdn), Insert,
// F1..F24, KP_Enter, KP_0..KP_9, XF86AudioRaiseVolume and any other keysym
// name of the "us" layout (case-insensitive); code:NN = XKB keycode as in
// Hyprland binds (evdev + 8); evdev:NN = evdev code. Modifiers: ctrl, shift,
// alt, super (logo/win/meta), altgr (ralt), rctrl, rshift, rsuper.
//
// Options:
//   --hold MS        press-to-release time of a tap (default 0: same batch)
//   --type-delay MS  pause between the characters of type: (default 0)
//   --log PATH|-     log every event: "<ns> press key=Up evdev=103 time_ms=..."
//   -f FILE|-        read further steps from FILE (whitespace separated, # comments)
//   --settle MS      wait after attaching when the seat had no keyboard before
//                    (default 100, see below)
//   --idle           attach a keyboard and send nothing until SIGTERM/SIGINT
//   --dry-run        resolve and print the steps, never connect
//   --check-env      run only the harness checks (no connection); exit 0 or 3
//
// The nested Hyprland has no physical keyboard: its seat advertises the
// keyboard capability only while a virtual keyboard exists, and clients bind
// wl_keyboard when it appears, so a key sent right after the first keyboard
// appears can be lost by a client that is still binding. Run one
// "vkbd --idle" per harness session (run-client.sh kbd .../vkbd --idle) to
// keep the capability on like a real keyboard does; without it, vkbd waits
// --settle ms before its first step whenever the seat had no keyboard.
//
// Every key event carries CLOCK_MONOTONIC milliseconds as its time (the clock
// libinput uses), and each change of the modifier state is sent with a
// modifiers request right after the key event, like a real keyboard. The
// keymap is the standard evdev/pc105/us keymap compiled by xkbcommon with the
// XKB_DEFAULT_* environment ignored, so keycodes mean the same as in the
// nested config's global "us" layout: binds match by keycode and by keysym
// (harness pitfall 6 does not apply). Keys still held at the end (press:
// without release:) are released before exiting, also on SIGINT/SIGTERM.
//
// Exit status: 0 ok, 1 runtime/protocol error, 2 usage, 3 refused (not the
// harness), 130 interrupted.
#include "common.h"

#include <errno.h>
#include <fcntl.h>
#include <linux/input-event-codes.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <xkbcommon/xkbcommon.h>

#include "virtual-keyboard-unstable-v1-client-protocol.h"

#define MAX_CHORD 8
#define MAX_HELD 32

enum step_kind { STEP_TAP, STEP_PRESS, STEP_RELEASE, STEP_PAUSE };

struct key {
    uint32_t evdev;
    char     name[40];
};

struct step {
    enum step_kind kind;
    int            nkeys;
    struct key     keys[MAX_CHORD];
    uint64_t       ms;  // STEP_PAUSE
};

static struct step* steps;
static int          nsteps, capsteps;

static struct xkb_context* ctx;
static struct xkb_keymap*  keymap;
static struct xkb_state*   xstate;

static struct wl_display*                      dpy;
static struct wl_seat*                         seat;
static uint32_t                                seat_caps;
static struct zwp_virtual_keyboard_manager_v1* mgr;
static struct zwp_virtual_keyboard_v1*         kb;
static int                                     sfd = -1;
static bool                                    logging;

static struct key held[MAX_HELD];
static int        nheld;
static uint32_t   sent_mods[4];

static uint64_t opt_hold_ms, opt_type_delay_ms, opt_settle_ms = 100;

static void usage(void) {
    fprintf(stderr,
            "usage: vkbd [--hold MS] [--type-delay MS] [--settle MS] [--log PATH|-] [-f FILE|-] [--dry-run|--check-env] STEP...\n"
            "       vkbd --idle [--log PATH|-]\n"
            "  STEP: CHORD (tap, e.g. alt+up) | MS (pause) | key:CHORD | press:CHORD | release:CHORD | type:TEXT\n"
            "  runs only inside the harness (run-client.sh -f); see the header of vkbd.c\n");
    exit(2);
}

static struct step* new_step(enum step_kind k) {
    if (nsteps == capsteps) {
        capsteps = capsteps ? capsteps * 2 : 64;
        steps    = realloc(steps, sizeof *steps * (size_t)capsteps);
        if (!steps) {
            fprintf(stderr, "vkbd: out of memory\n");
            exit(1);
        }
    }
    struct step* s = &steps[nsteps++];
    memset(s, 0, sizeof *s);
    s->kind = k;
    return s;
}

// ---- key names -----------------------------------------------------------------

static const struct {
    const char* name;
    uint32_t    evdev;
} MODS[] = {
    {"ctrl", KEY_LEFTCTRL},   {"control", KEY_LEFTCTRL}, {"lctrl", KEY_LEFTCTRL},   {"rctrl", KEY_RIGHTCTRL},
    {"shift", KEY_LEFTSHIFT}, {"lshift", KEY_LEFTSHIFT}, {"rshift", KEY_RIGHTSHIFT}, {"alt", KEY_LEFTALT},
    {"lalt", KEY_LEFTALT},    {"ralt", KEY_RIGHTALT},    {"altgr", KEY_RIGHTALT},    {"super", KEY_LEFTMETA},
    {"lsuper", KEY_LEFTMETA}, {"logo", KEY_LEFTMETA},    {"win", KEY_LEFTMETA},      {"meta", KEY_LEFTMETA},
    {"mod4", KEY_LEFTMETA},   {"rsuper", KEY_RIGHTMETA},
};

static const struct {
    const char* alias;
    const char* keysym;
} ALIASES[] = {
    {"enter", "Return"},      {"ret", "Return"},          {"esc", "Escape"},      {"del", "Delete"},
    {"bksp", "BackSpace"},    {"backspace", "BackSpace"}, {"pgup", "Prior"},      {"pageup", "Prior"},
    {"pgdn", "Next"},         {"pagedown", "Next"},       {"ins", "Insert"},      {"kpenter", "KP_Enter"},
    {"caps", "Caps_Lock"},    {"capslock", "Caps_Lock"},  {"spc", "space"},       {"volup", "XF86AudioRaiseVolume"},
    {"voldown", "XF86AudioLowerVolume"},                  {"mute", "XF86AudioMute"},
};

// Finds the key producing sym at level 0 (no modifier) or level 1 (Shift) of
// layout 0. Level 1 is accepted only if Shift really selects it.
static bool find_keysym(xkb_keysym_t sym, uint32_t* evdev, bool* shift) {
    xkb_keycode_t min = xkb_keymap_min_keycode(keymap), max = xkb_keymap_max_keycode(keymap);
    for (xkb_level_index_t level = 0; level < 2; level++) {
        for (xkb_keycode_t kc = min; kc <= max; kc++) {
            if (kc < 9 || xkb_keymap_num_layouts_for_key(keymap, kc) < 1 || xkb_keymap_num_levels_for_key(keymap, kc, 0) <= level)
                continue;
            const xkb_keysym_t* syms;
            int                 n = xkb_keymap_key_get_syms_by_level(keymap, kc, 0, level, &syms);
            for (int i = 0; i < n; i++) {
                if (syms[i] != sym)
                    continue;
                if (level == 1) {  // check that Shift gives this symbol
                    struct xkb_state* t = xkb_state_new(keymap);
                    xkb_state_update_key(t, KEY_LEFTSHIFT + 8, XKB_KEY_DOWN);
                    bool ok = xkb_state_key_get_one_sym(t, kc) == sym;
                    xkb_state_unref(t);
                    if (!ok)
                        continue;
                }
                *evdev = kc - 8;
                *shift = level == 1;
                return true;
            }
        }
    }
    return false;
}

static bool parse_uint(const char* s, uint64_t* out) {
    char* end;
    errno           = 0;
    unsigned long long v = strtoull(s, &end, 10);
    if (errno || end == s || *end || s[0] == '-')
        return false;
    *out = v;
    return true;
}

// Resolves one key name; may add an implicit Shift (returned in *shift).
static bool resolve_key(const char* name, struct key* k, bool* shift) {
    uint64_t v;
    *shift = false;
    snprintf(k->name, sizeof k->name, "%s", name);
    for (size_t i = 0; i < sizeof MODS / sizeof MODS[0]; i++)
        if (!strcasecmp(name, MODS[i].name)) {
            k->evdev = MODS[i].evdev;
            return true;
        }
    if (!strncasecmp(name, "code:", 5)) {
        if (!parse_uint(name + 5, &v) || v < 9 || v > 255 + 8)
            return false;
        k->evdev = (uint32_t)v - 8;
        return true;
    }
    if (!strncasecmp(name, "evdev:", 6)) {
        if (!parse_uint(name + 6, &v) || v < 1 || v > 255)
            return false;
        k->evdev = (uint32_t)v;
        return true;
    }
    const char* symname = name;
    for (size_t i = 0; i < sizeof ALIASES / sizeof ALIASES[0]; i++)
        if (!strcasecmp(name, ALIASES[i].alias))
            symname = ALIASES[i].keysym;
    xkb_keysym_t sym = xkb_keysym_from_name(symname, XKB_KEYSYM_NO_FLAGS);
    if (sym == XKB_KEY_NoSymbol)
        sym = xkb_keysym_from_name(symname, XKB_KEYSYM_CASE_INSENSITIVE);
    if (sym == XKB_KEY_NoSymbol)
        return false;
    return find_keysym(sym, &k->evdev, shift);
}

static void parse_chord(const char* chord, struct step* s) {
    char buf[256];
    if (strlen(chord) >= sizeof buf || !*chord) {
        fprintf(stderr, "vkbd: bad chord '%s'\n", chord);
        exit(2);
    }
    snprintf(buf, sizeof buf, "%s", chord);
    char* save = NULL;
    for (char* part = strtok_r(buf, "+", &save); part; part = strtok_r(NULL, "+", &save)) {
        struct key k;
        bool       shift;
        if (!resolve_key(part, &k, &shift)) {
            fprintf(stderr, "vkbd: unknown key '%s' in '%s' (not on the us layout at level 1 or Shift+level 2; "
                            "use 'plus' for +, code:NN for keypad digits)\n", part, chord);
            exit(2);
        }
        if (s->nkeys + (shift ? 2 : 1) > MAX_CHORD) {
            fprintf(stderr, "vkbd: too many keys in '%s'\n", chord);
            exit(2);
        }
        if (shift) {
            bool have = false;
            for (int i = 0; i < s->nkeys; i++)
                have |= s->keys[i].evdev == KEY_LEFTSHIFT || s->keys[i].evdev == KEY_RIGHTSHIFT;
            if (!have)
                s->keys[s->nkeys++] = (struct key){KEY_LEFTSHIFT, "shift"};
        }
        s->keys[s->nkeys++] = k;
    }
}

static void parse_type(const char* text) {
    for (const unsigned char* p = (const unsigned char*)text; *p; p++) {
        if (*p >= 0x80) {
            fprintf(stderr, "vkbd: type: only ASCII text is supported\n");
            exit(2);
        }
        xkb_keysym_t sym = *p == '\n' ? XKB_KEY_Return : *p == '\t' ? XKB_KEY_Tab : xkb_utf32_to_keysym(*p);
        struct key   k;
        bool         shift;
        if (sym == XKB_KEY_NoSymbol || !find_keysym(sym, &k.evdev, &shift)) {
            fprintf(stderr, "vkbd: type: character 0x%02x is not on the us layout\n", *p);
            exit(2);
        }
        if (*p >= 0x21 && *p < 0x7f)
            snprintf(k.name, sizeof k.name, "'%c'", *p);
        else
            xkb_keysym_get_name(sym, k.name, sizeof k.name);
        if (p != (const unsigned char*)text && opt_type_delay_ms)
            new_step(STEP_PAUSE)->ms = opt_type_delay_ms;
        struct step* s = new_step(STEP_TAP);
        if (shift)
            s->keys[s->nkeys++] = (struct key){KEY_LEFTSHIFT, "shift"};
        s->keys[s->nkeys++] = k;
    }
}

static void parse_step(const char* a) {
    uint64_t ms;
    if (parse_uint(a, &ms) || (!strncmp(a, "sleep:", 6) && parse_uint(a + 6, &ms))) {
        if (ms > 3600000) {
            fprintf(stderr, "vkbd: pause %s too long\n", a);
            exit(2);
        }
        new_step(STEP_PAUSE)->ms = ms;
    } else if (!strncmp(a, "press:", 6)) {
        parse_chord(a + 6, new_step(STEP_PRESS));
    } else if (!strncmp(a, "release:", 8)) {
        parse_chord(a + 8, new_step(STEP_RELEASE));
    } else if (!strncmp(a, "type:", 5)) {
        parse_type(a + 5);
    } else if (!strncmp(a, "key:", 4)) {
        parse_chord(a + 4, new_step(STEP_TAP));
    } else {
        parse_chord(a, new_step(STEP_TAP));
    }
}

static void parse_file(const char* path) {
    FILE* f = strcmp(path, "-") ? fopen(path, "re") : stdin;
    if (!f) {
        fprintf(stderr, "vkbd: cannot open %s: %s\n", path, strerror(errno));
        exit(2);
    }
    char line[4096];
    while (fgets(line, sizeof line, f)) {
        char* hash = strchr(line, '#');
        if (hash)
            *hash = 0;
        char* save = NULL;
        for (char* tok = strtok_r(line, " \t\r\n", &save); tok; tok = strtok_r(NULL, " \t\r\n", &save))
            parse_step(tok);
    }
    if (f != stdin)
        fclose(f);
}

// ---- sending ---------------------------------------------------------------------

static int find_held(uint32_t evdev) {
    for (int i = 0; i < nheld; i++)
        if (held[i].evdev == evdev)
            return i;
    return -1;
}

static void send_key(const struct key* k, bool down) {
    uint32_t t = now_ms();
    zwp_virtual_keyboard_v1_key(kb, t, k->evdev, down ? WL_KEYBOARD_KEY_STATE_PRESSED : WL_KEYBOARD_KEY_STATE_RELEASED);
    if (logging)
        logln(down ? "press" : "release", "key=%s evdev=%u time_ms=%u", k->name, k->evdev, t);
    xkb_state_update_key(xstate, k->evdev + 8, down ? XKB_KEY_DOWN : XKB_KEY_UP);
    uint32_t m[4] = {
        xkb_state_serialize_mods(xstate, XKB_STATE_MODS_DEPRESSED),
        xkb_state_serialize_mods(xstate, XKB_STATE_MODS_LATCHED),
        xkb_state_serialize_mods(xstate, XKB_STATE_MODS_LOCKED),
        xkb_state_serialize_layout(xstate, XKB_STATE_LAYOUT_EFFECTIVE),
    };
    if (memcmp(m, sent_mods, sizeof m)) {
        zwp_virtual_keyboard_v1_modifiers(kb, m[0], m[1], m[2], m[3]);
        memcpy(sent_mods, m, sizeof m);
        if (logging)
            logln("mods", "depressed=0x%x latched=0x%x locked=0x%x group=%u", m[0], m[1], m[2], m[3]);
    }
    if (down) {
        if (nheld < MAX_HELD)
            held[nheld++] = *k;
    } else {
        int i = find_held(k->evdev);
        if (i >= 0)
            memmove(&held[i], &held[i + 1], sizeof held[0] * (size_t)(nheld - i - 1)), nheld--;
    }
}

static void release_all(void) {
    while (nheld > 0) {
        struct key k = held[nheld - 1];
        send_key(&k, false);
    }
}

// Sleeps until the CLOCK_MONOTONIC deadline while watching the connection and
// the signals. 0 = reached, -1 = connection error, -2 = signal.
static int sleep_until(uint64_t deadline) {
    for (;;) {
        uint64_t now = now_ns();
        if (now >= deadline)
            return 0;
        uint64_t        rem = deadline - now;
        struct timespec ts  = {(time_t)(rem / 1000000000ull), (long)(rem % 1000000000ull)};
        while (wl_display_prepare_read(dpy) != 0)
            if (wl_display_dispatch_pending(dpy) < 0)
                return -1;
        if (wl_display_flush(dpy) < 0 && errno != EAGAIN) {
            wl_display_cancel_read(dpy);
            return -1;
        }
        struct pollfd p[2] = {{wl_display_get_fd(dpy), POLLIN, 0}, {sfd, POLLIN, 0}};
        int           r    = ppoll(p, 2, &ts, NULL);
        if (r < 0 && errno != EINTR) {
            wl_display_cancel_read(dpy);
            return -1;
        }
        if (r > 0 && (p[0].revents & (POLLIN | POLLERR | POLLHUP))) {
            if (wl_display_read_events(dpy) < 0)
                return -1;
        } else {
            wl_display_cancel_read(dpy);
        }
        if (wl_display_dispatch_pending(dpy) < 0)
            return -1;
        if (r > 0 && (p[1].revents & POLLIN) && signals_read(sfd))
            return -2;
    }
}

static int flush_now(void) {
    while (wl_display_flush(dpy) < 0) {
        if (errno != EAGAIN)
            return -1;
        struct pollfd pf = {wl_display_get_fd(dpy), POLLOUT, 0};
        poll(&pf, 1, 1000);
    }
    return 0;
}

static int run_steps(void) {
    uint64_t t = now_ns();
    for (int i = 0; i < nsteps; i++) {
        struct step* s = &steps[i];
        int          rc;
        switch (s->kind) {
            case STEP_PAUSE:
                t += s->ms * 1000000ull;
                if ((rc = sleep_until(t)))
                    return rc;
                break;
            case STEP_PRESS:
                for (int k = 0; k < s->nkeys; k++)
                    if (find_held(s->keys[k].evdev) < 0)
                        send_key(&s->keys[k], true);
                break;
            case STEP_RELEASE:
                for (int k = s->nkeys - 1; k >= 0; k--)
                    if (find_held(s->keys[k].evdev) >= 0)
                        send_key(&s->keys[k], false);
                break;
            case STEP_TAP: {
                bool mine[MAX_CHORD] = {false};
                for (int k = 0; k < s->nkeys; k++)
                    if (find_held(s->keys[k].evdev) < 0) {
                        send_key(&s->keys[k], true);
                        mine[k] = true;
                    }
                if (opt_hold_ms) {
                    if (flush_now())
                        return -1;
                    t += opt_hold_ms * 1000000ull;
                    if ((rc = sleep_until(t)))
                        return rc;
                }
                for (int k = s->nkeys - 1; k >= 0; k--)
                    if (mine[k])
                        send_key(&s->keys[k], false);
                break;
            }
        }
        if (flush_now())
            return -1;
    }
    return 0;
}

// ---- setup -------------------------------------------------------------------

static void seat_capabilities(void* data, struct wl_seat* s, uint32_t caps) {
    UNUSED(data), UNUSED(s);
    seat_caps = caps;
}
static void seat_name(void* data, struct wl_seat* s, const char* name) {
    UNUSED(data), UNUSED(s), UNUSED(name);
}
static const struct wl_seat_listener seat_listener = {.capabilities = seat_capabilities, .name = seat_name};

static void on_global(void* data, struct wl_registry* reg, uint32_t name, const char* iface, uint32_t version) {
    UNUSED(data);
    UNUSED(version);
    if (!strcmp(iface, wl_seat_interface.name) && !seat) {
        seat = wl_registry_bind(reg, name, &wl_seat_interface, 1);
        wl_seat_add_listener(seat, &seat_listener, NULL);
    }
    else if (!strcmp(iface, zwp_virtual_keyboard_manager_v1_interface.name) && !mgr)
        mgr = wl_registry_bind(reg, name, &zwp_virtual_keyboard_manager_v1_interface, 1);
}
static void on_global_remove(void* data, struct wl_registry* reg, uint32_t name) {
    UNUSED(data);
    UNUSED(reg);
    UNUSED(name);
}
static const struct wl_registry_listener registry_listener = {.global = on_global, .global_remove = on_global_remove};

static int upload_keymap(void) {
    char* str = xkb_keymap_get_as_string(keymap, XKB_KEYMAP_FORMAT_TEXT_V1);
    if (!str)
        return -1;
    size_t size = strlen(str) + 1;
    int    fd   = memfd_create("vkbd-keymap", MFD_CLOEXEC | MFD_ALLOW_SEALING);
    if (fd < 0 || ftruncate(fd, (off_t)size) < 0) {
        free(str);
        return -1;
    }
    for (size_t off = 0; off < size;) {
        ssize_t w = pwrite(fd, str + off, size - off, (off_t)off);
        if (w <= 0) {
            close(fd);
            free(str);
            return -1;
        }
        off += (size_t)w;
    }
    fcntl(fd, F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_WRITE | F_SEAL_SEAL);
    zwp_virtual_keyboard_v1_keymap(kb, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fd, (uint32_t)size);
    close(fd);  // libwayland has dup'ed it
    free(str);
    return 0;
}

static void print_steps(void) {
    for (int i = 0; i < nsteps; i++) {
        struct step* s = &steps[i];
        if (s->kind == STEP_PAUSE) {
            printf("pause %llu ms\n", (unsigned long long)s->ms);
            continue;
        }
        printf("%s", s->kind == STEP_TAP ? "tap" : s->kind == STEP_PRESS ? "press" : "release");
        for (int k = 0; k < s->nkeys; k++)
            printf(" %s(evdev %u, code:%u)", s->keys[k].name, s->keys[k].evdev, s->keys[k].evdev + 8);
        printf("\n");
    }
}

int main(int argc, char** argv) {
    const char* logpath = NULL;
    bool        dry = false, check_env = false, idle = false;

    ctx = xkb_context_new(XKB_CONTEXT_NO_ENVIRONMENT_NAMES);
    if (!ctx) {
        fprintf(stderr, "vkbd: xkb_context_new failed\n");
        return 1;
    }
    struct xkb_rule_names names = {.rules = "evdev", .model = "pc105", .layout = "us", .variant = "", .options = ""};
    keymap                      = xkb_keymap_new_from_names(ctx, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
    if (!keymap) {
        fprintf(stderr, "vkbd: cannot compile the us keymap\n");
        return 1;
    }
    xstate = xkb_state_new(keymap);

    for (int i = 1; i < argc; i++) {
        const char* a = argv[i];
        if (!strcmp(a, "--hold") && i + 1 < argc) {
            if (!parse_uint(argv[++i], &opt_hold_ms) || opt_hold_ms > 60000)
                usage();
        } else if (!strcmp(a, "--type-delay") && i + 1 < argc) {
            if (!parse_uint(argv[++i], &opt_type_delay_ms) || opt_type_delay_ms > 60000)
                usage();
        } else if (!strcmp(a, "--settle") && i + 1 < argc) {
            if (!parse_uint(argv[++i], &opt_settle_ms) || opt_settle_ms > 10000)
                usage();
        } else if (!strcmp(a, "--idle")) {
            idle = true;
        } else if (!strcmp(a, "--log") && i + 1 < argc) {
            logpath = argv[++i];
        } else if (!strcmp(a, "-f") && i + 1 < argc) {
            parse_file(argv[++i]);
        } else if (!strcmp(a, "--dry-run")) {
            dry = true;
        } else if (!strcmp(a, "--check-env")) {
            check_env = true;
        } else if (!strcmp(a, "-h") || !strcmp(a, "--help")) {
            usage();
        } else if (!strcmp(a, "--")) {
            for (i++; i < argc; i++)
                parse_step(argv[i]);
        } else {
            parse_step(a);
        }
    }

    if (check_env) {
        struct harness h;
        char           why[512];
        if (harness_check_env(&h, why, sizeof why)) {
            fprintf(stderr, "vkbd: REFUSING: %s\n", why);
            return 3;
        }
        printf("ok sig=%s wl=%s pid=%d\n", h.sig, h.wl, (int)h.pid);
        return 0;
    }
    if (dry) {
        print_steps();
        return 0;
    }
    if (idle == (nsteps > 0))
        usage();

    sfd = signals_fd();
    if (sfd < 0) {
        fprintf(stderr, "vkbd: signalfd failed\n");
        return 1;
    }
    struct harness h;
    dpy = harness_connect("vkbd", &h);  // exits with 3 unless this is the nested harness instance
    if (logpath) {
        logging = true;
        log_open(logpath);
        logln("guard", "ok sig=%s wl=%s pid=%d", h.sig, h.wl, (int)h.pid);
    }

    struct wl_registry* reg = wl_display_get_registry(dpy);
    wl_registry_add_listener(reg, &registry_listener, NULL);
    if (wl_display_roundtrip(dpy) < 0 || !seat || !mgr) {
        fprintf(stderr, "vkbd: the compositor has no %s\n", !seat ? "wl_seat" : "zwp_virtual_keyboard_manager_v1");
        return 1;
    }
    if (wl_display_roundtrip(dpy) < 0) {  // the seat's capabilities, before our keyboard exists
        log_display_error("vkbd", dpy);
        return 1;
    }
    bool had_keyboard = seat_caps & WL_SEAT_CAPABILITY_KEYBOARD;
    kb = zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(mgr, seat);
    if (upload_keymap() < 0) {
        fprintf(stderr, "vkbd: keymap upload failed\n");
        return 1;
    }
    if (wl_display_roundtrip(dpy) < 0) {
        log_display_error("vkbd", dpy);
        return 1;
    }
    if (idle) {  // keep the seat's keyboard capability on until told to stop
        if (logging)
            logev("idle");
        int rc = sleep_until(UINT64_MAX);
        if (logging)
            logln("idle_end", "reason=%s", rc == -2 ? "signal" : "connection");
        if (rc == -1)
            log_display_error("vkbd", dpy);
        zwp_virtual_keyboard_v1_destroy(kb);
        wl_display_roundtrip(dpy);
        wl_display_disconnect(dpy);
        log_close();
        return rc == -2 ? 0 : 1;
    }
    if (!had_keyboard && opt_settle_ms) {
        // the seat just gained its keyboard: give clients time to bind wl_keyboard
        if (logging)
            logln("settle", "ms=%llu reason=no_keyboard_before", (unsigned long long)opt_settle_ms);
        int rc = sleep_until(now_ns() + opt_settle_ms * 1000000ull);
        if (rc == -1) {
            log_display_error("vkbd", dpy);
            return 1;
        }
        if (rc == -2) {
            wl_display_disconnect(dpy);
            return 130;
        }
    }
    if (logging)
        logln("start", "steps=%d hold_ms=%llu had_keyboard=%d", nsteps, (unsigned long long)opt_hold_ms, had_keyboard);

    int rc = run_steps();
    if (rc == -1) {
        log_display_error("vkbd", dpy);
        return 1;
    }
    release_all();
    flush_now();
    int status = rc == -2 ? 130 : 0;
    if (wl_display_roundtrip(dpy) < 0) {
        log_display_error("vkbd", dpy);
        status = 1;
    }
    if (logging)
        logev(rc == -2 ? "interrupted" : "done");
    zwp_virtual_keyboard_v1_destroy(kb);
    wl_display_roundtrip(dpy);
    wl_display_disconnect(dpy);
    log_close();
    xkb_state_unref(xstate);
    xkb_keymap_unref(keymap);
    xkb_context_unref(ctx);
    free(steps);
    return status;
}
