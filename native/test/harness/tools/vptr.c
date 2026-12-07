// vptr: virtual pointer for the NESTED compositor (wlr-virtual-pointer-unstable-v1).
// Connects to $WAYLAND_DISPLAY (run it through run-client.sh -f, which points
// it at the nested socket) and executes a sequence of commands:
//
//   abs X Y W H      absolute move to (X,Y) in a W x H box. Hyprland maps the box
//                    to the whole layout (bounding box of all outputs), so pass the
//                    layout size, e.g. 5120 1440 for two 2560x1440 outputs
//   rel DX DY        relative motion
//   down [BTN]       press  (BTN: left|right|middle or a linux button code; default left)
//   up [BTN]         release
//   click [BTN]      press + release
//   scroll N         N wheel notches (positive = down)
//   sleep MS         flush and wait
//
// e.g. vptr abs 1280 720 5120 1440 click     (click the centre of NESTED-1)
//      vptr abs 100 100 5120 1440 down sleep 50 rel 400 0 sleep 50 up   (drag)
//
// build: gcc -O2 -Wall -o vptr vptr.c gen/wlr-virtual-pointer-unstable-v1-protocol.c
//            -Igen $(pkg-config --cflags --libs wayland-client)
#define _POSIX_C_SOURCE 200809L
#include <linux/input-event-codes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <wayland-client.h>

#include "wlr-virtual-pointer-unstable-v1-client-protocol.h"

static struct wl_seat* seat;
static struct zwlr_virtual_pointer_manager_v1* manager;
static uint32_t manager_version;

static void on_global(void* data, struct wl_registry* reg, uint32_t name, const char* iface, uint32_t version) {
    (void)data;
    if (!strcmp(iface, wl_seat_interface.name) && !seat)
        seat = wl_registry_bind(reg, name, &wl_seat_interface, 1);
    else if (!strcmp(iface, zwlr_virtual_pointer_manager_v1_interface.name)) {
        manager_version = version < 2 ? version : 2;
        manager = wl_registry_bind(reg, name, &zwlr_virtual_pointer_manager_v1_interface, manager_version);
    }
}
static void on_global_remove(void* data, struct wl_registry* reg, uint32_t name) {
    (void)data; (void)reg; (void)name;
}
static const struct wl_registry_listener registry_listener = {on_global, on_global_remove};

static uint32_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint32_t)(ts.tv_sec * 1000 + ts.tv_nsec / 1000000);
}

static uint32_t button_code(const char* s) {
    if (!s || !strcmp(s, "left")) return BTN_LEFT;
    if (!strcmp(s, "right")) return BTN_RIGHT;
    if (!strcmp(s, "middle")) return BTN_MIDDLE;
    return (uint32_t)strtoul(s, NULL, 0);
}

static int is_button_arg(const char* s) {
    return s && (!strcmp(s, "left") || !strcmp(s, "right") || !strcmp(s, "middle") || (s[0] >= '0' && s[0] <= '9'));
}

static void die_usage(const char* msg) {
    fprintf(stderr, "vptr: %s\n", msg);
    exit(2);
}

int main(int argc, char** argv) {
    struct wl_display* dpy = wl_display_connect(NULL);
    if (!dpy) die_usage("cannot connect to $WAYLAND_DISPLAY");
    struct wl_registry* reg = wl_display_get_registry(dpy);
    wl_registry_add_listener(reg, &registry_listener, NULL);
    wl_display_roundtrip(dpy);
    if (!manager) die_usage("compositor has no zwlr_virtual_pointer_manager_v1");

    struct zwlr_virtual_pointer_v1* p = zwlr_virtual_pointer_manager_v1_create_virtual_pointer(manager, seat);

    for (int i = 1; i < argc; i++) {
        const char* c = argv[i];
        if (!strcmp(c, "abs")) {
            if (i + 4 >= argc) die_usage("abs X Y W H");
            uint32_t x = strtoul(argv[i + 1], NULL, 0), y = strtoul(argv[i + 2], NULL, 0);
            uint32_t w = strtoul(argv[i + 3], NULL, 0), h = strtoul(argv[i + 4], NULL, 0);
            i += 4;
            zwlr_virtual_pointer_v1_motion_absolute(p, now_ms(), x, y, w, h);
            zwlr_virtual_pointer_v1_frame(p);
        } else if (!strcmp(c, "rel")) {
            if (i + 2 >= argc) die_usage("rel DX DY");
            double dx = atof(argv[i + 1]), dy = atof(argv[i + 2]);
            i += 2;
            zwlr_virtual_pointer_v1_motion(p, now_ms(), wl_fixed_from_double(dx), wl_fixed_from_double(dy));
            zwlr_virtual_pointer_v1_frame(p);
        } else if (!strcmp(c, "down") || !strcmp(c, "up") || !strcmp(c, "click")) {
            const char* b = (i + 1 < argc && is_button_arg(argv[i + 1])) ? argv[++i] : NULL;
            uint32_t code = button_code(b);
            if (strcmp(c, "up")) {
                zwlr_virtual_pointer_v1_button(p, now_ms(), code, WL_POINTER_BUTTON_STATE_PRESSED);
                zwlr_virtual_pointer_v1_frame(p);
            }
            if (strcmp(c, "down")) {
                if (!strcmp(c, "click")) {
                    wl_display_flush(dpy);
                    nanosleep(&(struct timespec){0, 30 * 1000000L}, NULL);
                }
                zwlr_virtual_pointer_v1_button(p, now_ms(), code, WL_POINTER_BUTTON_STATE_RELEASED);
                zwlr_virtual_pointer_v1_frame(p);
            }
        } else if (!strcmp(c, "scroll")) {
            if (i + 1 >= argc) die_usage("scroll N");
            int n = atoi(argv[++i]);
            zwlr_virtual_pointer_v1_axis_source(p, WL_POINTER_AXIS_SOURCE_WHEEL);
            if (manager_version >= 2)
                zwlr_virtual_pointer_v1_axis_discrete(p, now_ms(), WL_POINTER_AXIS_VERTICAL_SCROLL, wl_fixed_from_double(15.0 * n), n);
            else
                zwlr_virtual_pointer_v1_axis(p, now_ms(), WL_POINTER_AXIS_VERTICAL_SCROLL, wl_fixed_from_double(15.0 * n));
            zwlr_virtual_pointer_v1_frame(p);
        } else if (!strcmp(c, "sleep")) {
            if (i + 1 >= argc) die_usage("sleep MS");
            long ms = atol(argv[++i]);
            wl_display_flush(dpy);
            nanosleep(&(struct timespec){ms / 1000, (ms % 1000) * 1000000L}, NULL);
        } else {
            fprintf(stderr, "vptr: unknown command '%s'\n", c);
            return 2;
        }
        wl_display_flush(dpy);
    }
    wl_display_roundtrip(dpy);
    zwlr_virtual_pointer_v1_destroy(p);
    wl_display_roundtrip(dpy);
    wl_display_disconnect(dpy);
    return 0;
}
