// sceneclient: test client for the harness scenes (NESTED harness only; refuses without HARNESS_DIR).
//   sceneclient wallpaper OUTPUT FILE.bgra W H   background layer on OUTPUT showing a raw BGRA
//                                                image (magick in.png -depth 8 BGRA:out.bgra)
//   sceneclient popsub                           toplevel 800x500 (app id m1-popsub, blue with a
//                                                100 px grid) + subsurface 240x160 at (40,60) (red)
//                                                + xdg_popup 300x140 at (500,300) (green, no grab)
// Every buffer has a 6 px white frame, so placement and scale can be measured in screenshots.
// Built by harness lib.sh (ensure_sceneclient) into $HOME/.cache/omaspaces-native/tools/.
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>
#include "xdg-shell-client-protocol.h"
#include "wlr-layer-shell-unstable-v1-client-protocol.h"

static struct wl_compositor* comp; static struct wl_subcompositor* subcomp; static struct wl_shm* shm;
static struct xdg_wm_base* wm; static struct zwlr_layer_shell_v1* lsh;
static struct wl_output* outs[8]; static char outnames[8][64]; static int nouts;

static void out_name(void* d, struct wl_output* o, const char* n) { (void)o; snprintf(outnames[(long)d], 64, "%s", n); }
static void out_geom(void* d, struct wl_output* o, int32_t a, int32_t b, int32_t c, int32_t e, int32_t f, const char* g, const char* h, int32_t i) { (void)d;(void)o;(void)a;(void)b;(void)c;(void)e;(void)f;(void)g;(void)h;(void)i; }
static void out_mode(void* d, struct wl_output* o, uint32_t a, int32_t b, int32_t c, int32_t e) { (void)d;(void)o;(void)a;(void)b;(void)c;(void)e; }
static void out_done(void* d, struct wl_output* o) { (void)d;(void)o; }
static void out_scale(void* d, struct wl_output* o, int32_t s) { (void)d;(void)o;(void)s; }
static void out_desc(void* d, struct wl_output* o, const char* s) { (void)d;(void)o;(void)s; }
static const struct wl_output_listener out_l = {out_geom, out_mode, out_done, out_scale, out_name, out_desc};

static void reg_global(void* d, struct wl_registry* r, uint32_t name, const char* iface, uint32_t v) {
    (void)d;
    if (!strcmp(iface, "wl_compositor")) comp = wl_registry_bind(r, name, &wl_compositor_interface, 4);
    else if (!strcmp(iface, "wl_subcompositor")) subcomp = wl_registry_bind(r, name, &wl_subcompositor_interface, 1);
    else if (!strcmp(iface, "wl_shm")) shm = wl_registry_bind(r, name, &wl_shm_interface, 1);
    else if (!strcmp(iface, "xdg_wm_base")) wm = wl_registry_bind(r, name, &xdg_wm_base_interface, 2);
    else if (!strcmp(iface, "zwlr_layer_shell_v1")) lsh = wl_registry_bind(r, name, &zwlr_layer_shell_v1_interface, v < 4 ? v : 4);
    else if (!strcmp(iface, "wl_output") && nouts < 8 && v >= 4) {
        outs[nouts] = wl_registry_bind(r, name, &wl_output_interface, 4);
        wl_output_add_listener(outs[nouts], &out_l, (void*)(long)nouts);
        nouts++;
    }
}
static void reg_remove(void* d, struct wl_registry* r, uint32_t n) { (void)d;(void)r;(void)n; }
static const struct wl_registry_listener reg_l = {reg_global, reg_remove};
static void wm_ping(void* d, struct xdg_wm_base* w, uint32_t s) { (void)d; xdg_wm_base_pong(w, s); }
static const struct xdg_wm_base_listener wm_l = {wm_ping};

static struct wl_buffer* make_buffer(int w, int h, uint32_t argb, const void* src) {
    int stride = w * 4, size = stride * h;
    int fd = memfd_create("sceneclient", MFD_CLOEXEC);
    if (fd < 0 || ftruncate(fd, size) < 0) { perror("memfd"); exit(1); }
    uint32_t* px = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (px == MAP_FAILED) { perror("mmap"); exit(1); }
    if (src) memcpy(px, src, size);
    else {
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++) {
                int edge = x < 6 || y < 6 || x >= w - 6 || y >= h - 6;          // white 6 px frame
                int grid = (x % 100) < 2 || (y % 100) < 2;                       // grid every 100 px
                px[y * w + x] = edge ? 0xffffffff : grid ? 0xff000000 : argb;
            }
    }
    struct wl_shm_pool* pool = wl_shm_create_pool(shm, fd, size);
    struct wl_buffer* b = wl_shm_pool_create_buffer(pool, 0, w, h, stride, WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool); munmap(px, size); close(fd);
    return b;
}

// ---- wallpaper
static struct wl_surface* wsurf; static struct wl_buffer* wbuf; static int ww, wh;
static void ls_conf(void* d, struct zwlr_layer_surface_v1* l, uint32_t s, uint32_t w, uint32_t h) {
    (void)d; (void)w; (void)h;
    zwlr_layer_surface_v1_ack_configure(l, s);
    wl_surface_attach(wsurf, wbuf, 0, 0);
    wl_surface_damage_buffer(wsurf, 0, 0, ww, wh);
    wl_surface_commit(wsurf);
}
static void ls_closed(void* d, struct zwlr_layer_surface_v1* l) { (void)d; (void)l; exit(0); }
static const struct zwlr_layer_surface_v1_listener ls_l = {ls_conf, ls_closed};

// ---- popsub
static struct wl_surface *tsurf, *ssurf, *psurf; static struct xdg_surface *txs, *pxs; static struct xdg_toplevel* top;
static struct wl_buffer *tbuf, *sbuf, *pbuf; static int popped;
static void make_popup(void);
static void tx_conf(void* d, struct xdg_surface* x, uint32_t s) {
    (void)d; xdg_surface_ack_configure(x, s);
    wl_surface_attach(tsurf, tbuf, 0, 0); wl_surface_damage_buffer(tsurf, 0, 0, 800, 500); wl_surface_commit(tsurf);
    if (!popped) { popped = 1; make_popup(); }
}
static const struct xdg_surface_listener tx_l = {tx_conf};
static void top_conf(void* d, struct xdg_toplevel* t, int32_t w, int32_t h, struct wl_array* st) { (void)d;(void)t;(void)w;(void)h;(void)st; }
static void top_close(void* d, struct xdg_toplevel* t) { (void)d;(void)t; exit(0); }
static void top_bounds(void* d, struct xdg_toplevel* t, int32_t w, int32_t h) { (void)d;(void)t;(void)w;(void)h; }
static void top_caps(void* d, struct xdg_toplevel* t, struct wl_array* c) { (void)d;(void)t;(void)c; }
static const struct xdg_toplevel_listener top_l = {top_conf, top_close, top_bounds, top_caps};
static void px_conf(void* d, struct xdg_surface* x, uint32_t s) {
    (void)d; xdg_surface_ack_configure(x, s);
    wl_surface_attach(psurf, pbuf, 0, 0); wl_surface_damage_buffer(psurf, 0, 0, 300, 140); wl_surface_commit(psurf);
}
static const struct xdg_surface_listener px_l = {px_conf};
static void pop_conf(void* d, struct xdg_popup* p, int32_t x, int32_t y, int32_t w, int32_t h) { (void)d;(void)p; fprintf(stderr, "popup configure %d,%d %dx%d\n", x, y, w, h); }
static void pop_done(void* d, struct xdg_popup* p) { (void)d;(void)p; fprintf(stderr, "popup dismissed\n"); }
static void pop_repos(void* d, struct xdg_popup* p, uint32_t t) { (void)d;(void)p;(void)t; }
static const struct xdg_popup_listener pop_l = {pop_conf, pop_done, pop_repos};
static void make_popup(void) {
    psurf = wl_compositor_create_surface(comp);
    pxs = xdg_wm_base_get_xdg_surface(wm, psurf);
    xdg_surface_add_listener(pxs, &px_l, NULL);
    struct xdg_positioner* pos = xdg_wm_base_create_positioner(wm);
    xdg_positioner_set_size(pos, 300, 140);
    xdg_positioner_set_anchor_rect(pos, 500, 300, 1, 1);
    xdg_positioner_set_anchor(pos, XDG_POSITIONER_ANCHOR_TOP_LEFT);
    xdg_positioner_set_gravity(pos, XDG_POSITIONER_GRAVITY_BOTTOM_RIGHT);
    struct xdg_popup* pop = xdg_surface_get_popup(pxs, txs, pos);
    xdg_popup_add_listener(pop, &pop_l, NULL);
    xdg_positioner_destroy(pos);
    wl_surface_commit(psurf);
}

int main(int argc, char** argv) {
    if (!getenv("HARNESS_DIR") || !*getenv("HARNESS_DIR")) { fprintf(stderr, "sceneclient: refusing: HARNESS_DIR not set (harness only)\n"); return 3; }
    struct wl_display* dpy = wl_display_connect(NULL);
    if (!dpy) { fprintf(stderr, "no display\n"); return 1; }
    struct wl_registry* reg = wl_display_get_registry(dpy);
    wl_registry_add_listener(reg, &reg_l, NULL);
    wl_display_roundtrip(dpy); wl_display_roundtrip(dpy);
    if (!comp || !shm || !wm) { fprintf(stderr, "missing globals\n"); return 1; }
    xdg_wm_base_add_listener(wm, &wm_l, NULL);
    if (argc == 6 && !strcmp(argv[1], "wallpaper")) {
        ww = atoi(argv[4]); wh = atoi(argv[5]);
        int fd = open(argv[3], O_RDONLY); if (fd < 0) { perror(argv[3]); return 1; }
        size_t size = (size_t)ww * wh * 4;
        void* img = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0); if (img == MAP_FAILED) { perror("mmap img"); return 1; }
        wbuf = make_buffer(ww, wh, 0, img);
        struct wl_output* o = NULL;
        for (int i = 0; i < nouts; i++) if (!strcmp(outnames[i], argv[2])) o = outs[i];
        if (!o || !lsh) { fprintf(stderr, "no output %s or no layer shell\n", argv[2]); return 1; }
        wsurf = wl_compositor_create_surface(comp);
        struct zwlr_layer_surface_v1* l = zwlr_layer_shell_v1_get_layer_surface(lsh, wsurf, o, ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND, "m1-wallpaper");
        zwlr_layer_surface_v1_add_listener(l, &ls_l, NULL);
        zwlr_layer_surface_v1_set_anchor(l, 15); zwlr_layer_surface_v1_set_size(l, 0, 0); zwlr_layer_surface_v1_set_exclusive_zone(l, -1);
        wl_surface_commit(wsurf);
    } else if (argc == 2 && !strcmp(argv[1], "popsub")) {
        if (!subcomp) { fprintf(stderr, "no subcompositor\n"); return 1; }
        tbuf = make_buffer(800, 500, 0xff2a3f8f, NULL); sbuf = make_buffer(240, 160, 0xffd03030, NULL); pbuf = make_buffer(300, 140, 0xff30b040, NULL);
        tsurf = wl_compositor_create_surface(comp);
        ssurf = wl_compositor_create_surface(comp);
        struct wl_subsurface* sub = wl_subcompositor_get_subsurface(subcomp, ssurf, tsurf);
        wl_subsurface_set_position(sub, 40, 60);
        wl_subsurface_set_desync(sub);
        wl_surface_attach(ssurf, sbuf, 0, 0); wl_surface_damage_buffer(ssurf, 0, 0, 240, 160); wl_surface_commit(ssurf);
        txs = xdg_wm_base_get_xdg_surface(wm, tsurf);
        xdg_surface_add_listener(txs, &tx_l, NULL);
        top = xdg_surface_get_toplevel(txs);
        xdg_toplevel_add_listener(top, &top_l, NULL);
        xdg_toplevel_set_app_id(top, "m1-popsub"); xdg_toplevel_set_title(top, "m1 popsub");
        xdg_surface_set_window_geometry(txs, 0, 0, 800, 500);
        xdg_toplevel_set_min_size(top, 800, 500); xdg_toplevel_set_max_size(top, 800, 500);
        wl_surface_commit(tsurf);
    } else { fprintf(stderr, "usage: sceneclient wallpaper OUTPUT FILE.bgra W H | popsub\n"); return 2; }
    while (wl_display_dispatch(dpy) != -1) {}
    return 0;
}
