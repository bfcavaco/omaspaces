// Shared code of the Omaspaces native test tools. See common.h.
#include "common.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/signalfd.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

// ---- time ----------------------------------------------------------------

uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

uint32_t now_ms(void) {
    return (uint32_t)(now_ns() / 1000000ull);
}

// ---- log -------------------------------------------------------------------

static FILE* g_log;

int log_open(const char* path) {
    if (!path || !strcmp(path, "-")) {
        g_log = stdout;
    } else {
        g_log = fopen(path, "ae");
        if (!g_log) {
            fprintf(stderr, "cannot open log %s: %s\n", path, strerror(errno));
            g_log = stdout;
            return -1;
        }
    }
    setvbuf(g_log, NULL, _IOLBF, 0);
    return 0;
}

void logln(const char* event, const char* fmt, ...) {
    FILE* f = g_log ? g_log : stdout;
    fprintf(f, "%llu %s", (unsigned long long)now_ns(), event);
    if (fmt && *fmt) {
        va_list ap;
        va_start(ap, fmt);
        fputc(' ', f);
        vfprintf(f, fmt, ap);
        va_end(ap);
    }
    fputc('\n', f);
}

void logev(const char* event) {
    FILE* f = g_log ? g_log : stdout;
    fprintf(f, "%llu %s\n", (unsigned long long)now_ns(), event);
}

void log_close(void) {
    if (g_log && g_log != stdout)
        fclose(g_log);
    else if (g_log)
        fflush(g_log);
    g_log = NULL;
}

// ---- harness guard -----------------------------------------------------------
//
// The tools must never reach the live session. Before connecting, every
// statement below must hold, otherwise the tool exits with status 3 and has
// sent nothing:
//   * HARNESS_DIR is set (run-client.sh sets it for every nested process) and
//     WAYLAND_SOCKET is not (libwayland would prefer it to WAYLAND_DISPLAY);
//   * WAYLAND_DISPLAY is a plain "wayland-N" equal to $HARNESS_DIR/state/wl_socket
//     and $XDG_RUNTIME_DIR/<it> is a socket;
//   * $HARNESS_DIR/state/sig is well formed, is not listed in state/live.sigs
//     (instances that existed before start.sh: the live session), and
//     HYPRLAND_INSTANCE_SIGNATURE, when set, equals it;
//   * that instance's lock file names state/hypr.pid and this socket, no live
//     instance's lock file names this socket or this pid, and no other
//     instance claims the socket;
//   * the pid runs "$HARNESS_DIR/conf/hyprland.lua" (its command line) and
//     carries HARNESS_DIR=$HARNESS_DIR (its environment): the live Hyprland
//     has neither.
// After connecting to the absolute socket path, SO_PEERCRED must name that
// same pid.

static int read_line(const char* path, int lineno, char* buf, size_t n) {
    FILE* f = fopen(path, "re");
    if (!f)
        return -1;
    char line[4096];
    int  i = 0, rc = -1;
    while (fgets(line, sizeof line, f)) {
        if (++i != lineno)
            continue;
        size_t l = strcspn(line, "\r\n");
        line[l] = 0;
        if (l + 1 <= n) {
            memcpy(buf, line, l + 1);
            rc = 0;
        }
        break;
    }
    fclose(f);
    return rc;
}

// snprintf that reports truncation (a truncated path is a refusal).
static bool fmt_ok(char* buf, size_t n, const char* fmt, ...) __attribute__((format(printf, 3, 4)));
static bool fmt_ok(char* buf, size_t n, const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int r = vsnprintf(buf, n, fmt, ap);
    va_end(ap);
    return r >= 0 && (size_t)r < n;
}

static bool is_wl_name(const char* s) {
    if (strncmp(s, "wayland-", 8) || !s[8] || strlen(s) > 20)
        return false;
    for (const char* p = s + 8; *p; p++)
        if (*p < '0' || *p > '9')
            return false;
    return true;
}

static bool is_digits(const char** p) {
    const char* s = *p;
    if (*s < '0' || *s > '9')
        return false;
    while (*s >= '0' && *s <= '9')
        s++;
    *p = s;
    return true;
}

static bool is_sig(const char* s) {  // ^[0-9a-f]{40}_[0-9]+_[0-9]+$
    for (int i = 0; i < 40; i++)
        if (!((s[i] >= '0' && s[i] <= '9') || (s[i] >= 'a' && s[i] <= 'f')))
            return false;
    const char* p = s + 40;
    if (*p++ != '_' || !is_digits(&p) || *p++ != '_' || !is_digits(&p))
        return false;
    return *p == 0;
}

static bool parse_pid(const char* s, pid_t* out) {
    char* end;
    errno    = 0;
    long v   = strtol(s, &end, 10);
    if (errno || end == s || *end || v <= 1 || v > INT_MAX)
        return false;
    *out = (pid_t)v;
    return true;
}

// Reads a /proc file of NUL-separated entries; returns its length or -1.
static ssize_t slurp(const char* path, char* buf, size_t cap) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return -1;
    size_t n = 0;
    while (n < cap) {
        ssize_t r = read(fd, buf + n, cap - n);
        if (r < 0 && errno == EINTR)
            continue;
        if (r < 0) {
            close(fd);
            return -1;
        }
        if (r == 0)
            break;
        n += (size_t)r;
    }
    close(fd);
    return (ssize_t)n;
}

static bool has_entry(const char* buf, size_t n, const char* want) {
    size_t wl = strlen(want), i = 0;
    while (i < n) {
        size_t l = strnlen(buf + i, n - i);
        if (l == wl && !memcmp(buf + i, want, wl))
            return true;
        i += l + 1;
    }
    return false;
}

#define REFUSE(...)                                                                                                                  \
    do {                                                                                                                             \
        snprintf(why, whylen, __VA_ARGS__);                                                                                         \
        rc = -1;                                                                                                                     \
        goto out;                                                                                                                    \
    } while (0)

int harness_check_env(struct harness* h, char* why, size_t whylen) {
    int   rc = 0;
    char  path[PATH_MAX + 64], line[256];
    char  live[64][256];
    int   nlive  = 0;
    char* procbuf = NULL;
    memset(h, 0, sizeof *h);

    const char* dir = getenv("HARNESS_DIR");
    if (!dir || !*dir)
        REFUSE("HARNESS_DIR is not set (run this tool through the harness's run-client.sh)");
    if (dir[0] != '/' || strlen(dir) >= sizeof h->dir)
        REFUSE("HARNESS_DIR '%s' is not an absolute path", dir);
    struct stat st;
    if (stat(dir, &st) || !S_ISDIR(st.st_mode))
        REFUSE("HARNESS_DIR '%s' is not a directory", dir);
    snprintf(h->dir, sizeof h->dir, "%s", dir);

    if (getenv("WAYLAND_SOCKET"))
        REFUSE("WAYLAND_SOCKET is set: refusing an inherited connection");

    const char* wl = getenv("WAYLAND_DISPLAY");
    if (!wl || !is_wl_name(wl))
        REFUSE("WAYLAND_DISPLAY '%s' is not a plain wayland-N name", wl ? wl : "(unset)");
    if (!fmt_ok(path, sizeof path, "%s/state/wl_socket", dir))
        REFUSE("path too long");
    if (read_line(path, 1, line, sizeof line) || !is_wl_name(line))
        REFUSE("no valid nested socket recorded in %s", path);
    if (strcmp(line, wl))
        REFUSE("WAYLAND_DISPLAY=%s is not the nested socket %s recorded by the harness", wl, line);
    snprintf(h->wl, sizeof h->wl, "%s", wl);

    const char* rt = getenv("XDG_RUNTIME_DIR");
    if (!rt || rt[0] != '/')
        REFUSE("XDG_RUNTIME_DIR is not an absolute path");
    if (!fmt_ok(path, sizeof path, "%s/%s", rt, wl))
        REFUSE("path too long");
    if (stat(path, &st) || !S_ISSOCK(st.st_mode))
        REFUSE("%s is not a socket", path);

    if (!fmt_ok(path, sizeof path, "%s/state/sig", dir))
        REFUSE("path too long");
    if (read_line(path, 1, line, sizeof line) || !is_sig(line))
        REFUSE("no valid nested signature recorded in %s", path);
    snprintf(h->sig, sizeof h->sig, "%s", line);

    if (!fmt_ok(path, sizeof path, "%s/state/live.sigs", dir))
        REFUSE("path too long");
    FILE* f = fopen(path, "re");
    if (!f)
        REFUSE("%s is missing: refusing to guess which instance is live", path);
    while (nlive < 64 && fgets(line, sizeof line, f)) {
        line[strcspn(line, "\r\n")] = 0;
        if (!*line)
            continue;
        snprintf(live[nlive++], sizeof live[0], "%s", line);
    }
    fclose(f);
    if (!nlive)
        REFUSE("%s is empty: refusing to guess which instance is live", path);
    for (int i = 0; i < nlive; i++)
        if (!strcmp(live[i], h->sig))
            REFUSE("the recorded signature is a LIVE instance");

    const char* envsig = getenv("HYPRLAND_INSTANCE_SIGNATURE");
    if (envsig && *envsig) {
        for (int i = 0; i < nlive; i++)
            if (!strcmp(live[i], envsig))
                REFUSE("HYPRLAND_INSTANCE_SIGNATURE is a LIVE instance");
        if (strcmp(envsig, h->sig))
            REFUSE("HYPRLAND_INSTANCE_SIGNATURE is not the nested instance %s", h->sig);
    }

    if (!fmt_ok(path, sizeof path, "%s/state/hypr.pid", dir))
        REFUSE("path too long");
    if (read_line(path, 1, line, sizeof line) || !parse_pid(line, &h->pid))
        REFUSE("no valid nested pid recorded in %s", path);

    if (!fmt_ok(path, sizeof path, "%s/hypr/%s/hyprland.lock", rt, h->sig))
        REFUSE("path too long");
    pid_t lockpid;
    if (read_line(path, 1, line, sizeof line) || !parse_pid(line, &lockpid))
        REFUSE("the nested instance is not running (no lock file %s)", path);
    if (lockpid != h->pid)
        REFUSE("lock pid %d != recorded nested pid %d", (int)lockpid, (int)h->pid);
    if (read_line(path, 2, line, sizeof line) || strcmp(line, wl))
        REFUSE("the nested instance's lock file does not name socket %s", wl);

    for (int i = 0; i < nlive; i++) {
        if (!is_sig(live[i]))
            continue;
        if (!fmt_ok(path, sizeof path, "%s/hypr/%s/hyprland.lock", rt, live[i]))
            REFUSE("path too long");
        if (!read_line(path, 2, line, sizeof line) && !strcmp(line, wl))
            REFUSE("socket %s belongs to a LIVE instance", wl);
        if (!read_line(path, 1, line, sizeof line) && parse_pid(line, &lockpid) && lockpid == h->pid)
            REFUSE("pid %d is a LIVE instance", (int)h->pid);
    }

    if (!fmt_ok(path, sizeof path, "%s/hypr", rt))
        REFUSE("path too long");
    DIR* d = opendir(path);
    if (!d)
        REFUSE("cannot list %s", path);
    struct dirent* e;
    while ((e = readdir(d))) {
        if (e->d_name[0] == '.' || !strcmp(e->d_name, h->sig))
            continue;
        if (!fmt_ok(path, sizeof path, "%s/hypr/%s/hyprland.lock", rt, e->d_name)) {
            closedir(d);
            REFUSE("path too long");
        }
        if (!read_line(path, 2, line, sizeof line) && !strcmp(line, wl)) {
            closedir(d);
            REFUSE("socket %s is also claimed by instance %.24s...", wl, e->d_name);
        }
    }
    closedir(d);

    const size_t cap = 1 << 20;
    procbuf          = malloc(cap);
    if (!procbuf)
        REFUSE("out of memory");
    char want[PATH_MAX + 64];
    if (!fmt_ok(path, sizeof path, "/proc/%d/cmdline", (int)h->pid))
        REFUSE("path too long");
    ssize_t n = slurp(path, procbuf, cap);
    snprintf(want, sizeof want, "%s/conf/hyprland.lua", dir);
    if (n <= 0 || !has_entry(procbuf, (size_t)n, want))
        REFUSE("pid %d does not run %s", (int)h->pid, want);
    if (!fmt_ok(path, sizeof path, "/proc/%d/environ", (int)h->pid))
        REFUSE("path too long");
    n = slurp(path, procbuf, cap);
    snprintf(want, sizeof want, "HARNESS_DIR=%s", dir);
    if (n <= 0 || !has_entry(procbuf, (size_t)n, want))
        REFUSE("pid %d does not carry %s in its environment", (int)h->pid, want);

out:
    free(procbuf);
    return rc;
}

int harness_check_peer(int fd, pid_t expected_pid, char* why, size_t whylen) {
    int           rc = 0;
    struct ucred  cred;
    socklen_t     len = sizeof cred;
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &len) || len != sizeof cred)
        REFUSE("SO_PEERCRED failed: %s", strerror(errno));
    if (cred.pid != expected_pid)
        REFUSE("the compositor at the other end is pid %d, not the nested Hyprland %d", (int)cred.pid, (int)expected_pid);
    if (cred.uid != getuid())
        REFUSE("the compositor at the other end runs as another user");
out:
    return rc;
}

int harness_hypr_socket(const struct harness* h, const char* name, char* why, size_t whylen) {
    int                rc = 0, fd = -1;
    struct sockaddr_un sa = {.sun_family = AF_UNIX};
    const char*        rt = getenv("XDG_RUNTIME_DIR");
    if (!h || !is_sig(h->sig) || h->pid <= 1)
        REFUSE("no checked nested instance");
    if (strcmp(name, ".socket.sock") && strcmp(name, ".socket2.sock"))
        REFUSE("unknown socket name %s", name);
    if (!rt || rt[0] != '/' || !fmt_ok(sa.sun_path, sizeof sa.sun_path, "%s/hypr/%s/%s", rt, h->sig, name))
        REFUSE("bad socket path");
    fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0)
        REFUSE("socket: %s", strerror(errno));
    if (connect(fd, (struct sockaddr*)&sa, sizeof sa))
        REFUSE("cannot connect to %s: %s", sa.sun_path, strerror(errno));
    if (harness_check_peer(fd, h->pid, why, whylen))
        rc = -1;
out:
    if (rc && fd >= 0)
        close(fd);
    return rc ? -1 : fd;
}

char* harness_hypr_request(const struct harness* h, const char* request, char* why, size_t whylen) {
    int fd = harness_hypr_socket(h, ".socket.sock", why, whylen);
    if (fd < 0)
        return NULL;
    size_t len = strlen(request), off = 0;
    while (off < len) {
        ssize_t w = write(fd, request + off, len - off);
        if (w < 0 && errno == EINTR)
            continue;
        if (w <= 0) {
            snprintf(why, whylen, "write: %s", strerror(errno));
            close(fd);
            return NULL;
        }
        off += (size_t)w;
    }
    size_t cap = 65536, n = 0;
    char*  buf = malloc(cap);
    while (buf) {
        if (n + 4096 > cap) {
            char* nb = cap < (64u << 20) ? realloc(buf, cap * 2) : NULL;
            if (!nb) {
                free(buf);
                buf = NULL;
                break;
            }
            buf = nb, cap *= 2;
        }
        struct pollfd pf = {fd, POLLIN, 0};
        if (poll(&pf, 1, 2000) <= 0) {  // Hyprland closes the socket after the reply
            snprintf(why, whylen, "no reply within 2 s");
            free(buf);
            buf = NULL;
            break;
        }
        ssize_t r = read(fd, buf + n, cap - n - 1);
        if (r < 0 && errno == EINTR)
            continue;
        if (r < 0) {
            snprintf(why, whylen, "read: %s", strerror(errno));
            free(buf);
            buf = NULL;
            break;
        }
        if (r == 0)
            break;
        n += (size_t)r;
    }
    close(fd);
    if (buf)
        buf[n] = 0;
    else if (!*why)
        snprintf(why, whylen, "out of memory");
    return buf;
}

struct wl_display* harness_connect(const char* tool, struct harness* h) {
    char why[512];
    if (harness_check_env(h, why, sizeof why)) {
        fprintf(stderr, "%s: REFUSING: %s\n", tool, why);
        exit(3);
    }
    char sock[PATH_MAX + 64];
    snprintf(sock, sizeof sock, "%s/%s", getenv("XDG_RUNTIME_DIR"), h->wl);
    unsetenv("WAYLAND_SOCKET");
    struct wl_display* d = wl_display_connect(sock);
    if (!d) {
        fprintf(stderr, "%s: cannot connect to %s: %s\n", tool, sock, strerror(errno));
        exit(3);
    }
    if (harness_check_peer(wl_display_get_fd(d), h->pid, why, sizeof why)) {
        wl_display_disconnect(d);
        fprintf(stderr, "%s: REFUSING: %s\n", tool, why);
        exit(3);
    }
    return d;
}

// ---- colours --------------------------------------------------------------

int parse_color(const char* s, uint32_t* argb) {
    if (*s == '#')
        s++;
    size_t l = strlen(s);
    if (l != 6 && l != 8)
        return -1;
    for (size_t i = 0; i < l; i++)
        if (!isxdigit((unsigned char)s[i]))
            return -1;
    unsigned long v = strtoul(s, NULL, 16);
    uint32_t      r, g, b, a = 255;
    if (l == 8) {
        r = (v >> 24) & 255, g = (v >> 16) & 255, b = (v >> 8) & 255, a = v & 255;
    } else {
        r = (v >> 16) & 255, g = (v >> 8) & 255, b = v & 255;
    }
    r = (r * a + 127) / 255, g = (g * a + 127) / 255, b = (b * a + 127) / 255;
    *argb = a << 24 | r << 16 | g << 8 | b;
    return 0;
}

// ---- shm buffers ------------------------------------------------------------

static void buffer_release(void* data, struct wl_buffer* wb) {
    UNUSED(wb);
    ((struct shmbuf*)data)->busy = false;
}
static const struct wl_buffer_listener buffer_listener = {.release = buffer_release};

int shmbuf_create(struct wl_shm* shm, struct shmbuf* b, int w, int h, bool alpha) {
    memset(b, 0, sizeof *b);
    if (w <= 0 || h <= 0 || w > 16384 || h > 16384)
        return -1;
    b->w = w, b->h = h, b->stride = w * 4;
    b->size = (size_t)b->stride * (size_t)h;
    int fd  = memfd_create("omaspaces-test-tool", MFD_CLOEXEC | MFD_ALLOW_SEALING);
    if (fd < 0)
        return -1;
    if (ftruncate(fd, (off_t)b->size) < 0) {
        close(fd);
        return -1;
    }
    void* p = mmap(NULL, b->size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (p == MAP_FAILED) {
        close(fd);
        return -1;
    }
    fcntl(fd, F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_SEAL);
    struct wl_shm_pool* pool = wl_shm_create_pool(shm, fd, (int32_t)b->size);
    b->buffer = wl_shm_pool_create_buffer(pool, 0, w, h, b->stride, alpha ? WL_SHM_FORMAT_ARGB8888 : WL_SHM_FORMAT_XRGB8888);
    wl_shm_pool_destroy(pool);
    close(fd);
    b->px = p;
    wl_buffer_add_listener(b->buffer, &buffer_listener, b);
    return 0;
}

void shmbuf_destroy(struct shmbuf* b) {
    if (b->buffer)
        wl_buffer_destroy(b->buffer);
    if (b->px)
        munmap(b->px, b->size);
    memset(b, 0, sizeof *b);
}

struct shmbuf* shmbuf_pick(struct wl_shm* shm, struct shmbuf* pool, int n, int w, int h, bool alpha) {
    for (int i = 0; i < n; i++)
        if (pool[i].buffer && !pool[i].busy && pool[i].w == w && pool[i].h == h)
            return &pool[i];
    for (int i = 0; i < n; i++) {
        if (pool[i].buffer && pool[i].busy)
            continue;
        shmbuf_destroy(&pool[i]);
        if (shmbuf_create(shm, &pool[i], w, h, alpha))
            return NULL;
        return &pool[i];
    }
    return NULL;
}

// ---- drawing ----------------------------------------------------------------

void fill_rect(struct shmbuf* b, int x, int y, int w, int h, uint32_t c) {
    int x0 = x < 0 ? 0 : x, y0 = y < 0 ? 0 : y;
    int x1 = x + w > b->w ? b->w : x + w, y1 = y + h > b->h ? b->h : y + h;
    if (x0 >= x1 || y0 >= y1)
        return;
    for (int yy = y0; yy < y1; yy++) {
        uint32_t* row = b->px + (size_t)yy * (size_t)(b->stride / 4);
        for (int xx = x0; xx < x1; xx++)
            row[xx] = c;
    }
}

// segments: bit 0 = a (top), 1 = b (top right), 2 = c (bottom right),
// 3 = d (bottom), 4 = e (bottom left), 5 = f (top left), 6 = g (middle)
static const uint8_t SEGMENTS[10] = {0x3F, 0x06, 0x5B, 0x4F, 0x66, 0x6D, 0x7D, 0x07, 0x7F, 0x6F};

static void digit_geom(int digit_h, int* dw, int* t, int* gap, int* pad) {
    *dw  = digit_h * 11 / 20;
    *t   = digit_h / 9 > 2 ? digit_h / 9 : 2;
    *gap = digit_h / 5;
    *pad = digit_h / 6;
}

void number_size(int digit_h, int ndigits, int* w, int* h) {
    int dw, t, gap, pad;
    digit_geom(digit_h, &dw, &t, &gap, &pad);
    *w = ndigits * dw + (ndigits - 1) * gap + 2 * pad;
    *h = digit_h + 2 * pad;
}

static void draw_digit(struct shmbuf* b, int x, int y, int w, int h, int t, int digit, uint32_t fg) {
    uint8_t s  = SEGMENTS[digit % 10];
    int     vh = (h - 3 * t) / 2;  // vertical segment length
    if (s & 0x01) fill_rect(b, x + t, y, w - 2 * t, t, fg);
    if (s & 0x02) fill_rect(b, x + w - t, y + t, t, vh, fg);
    if (s & 0x04) fill_rect(b, x + w - t, y + 2 * t + vh, t, vh, fg);
    if (s & 0x08) fill_rect(b, x + t, y + h - t, w - 2 * t, t, fg);
    if (s & 0x10) fill_rect(b, x, y + 2 * t + vh, t, vh, fg);
    if (s & 0x20) fill_rect(b, x, y + t, t, vh, fg);
    if (s & 0x40) fill_rect(b, x + t, y + t + vh, w - 2 * t, t, fg);
}

void draw_number(struct shmbuf* b, int x, int y, int digit_h, int ndigits, uint64_t value, uint32_t fg, uint32_t bg) {
    int dw, t, gap, pad, bw, bh;
    digit_geom(digit_h, &dw, &t, &gap, &pad);
    number_size(digit_h, ndigits, &bw, &bh);
    fill_rect(b, x, y, bw, bh, bg);
    for (int i = ndigits - 1; i >= 0; i--) {
        draw_digit(b, x + pad + i * (dw + gap), y + pad, dw, digit_h, t, (int)(value % 10), fg);
        value /= 10;
    }
}

// ---- signals and the event loop --------------------------------------------------

int signals_fd(void) {
    sigset_t m;
    sigemptyset(&m);
    sigaddset(&m, SIGINT);
    sigaddset(&m, SIGTERM);
    sigaddset(&m, SIGHUP);
    sigaddset(&m, SIGUSR1);
    sigaddset(&m, SIGUSR2);
    signal(SIGPIPE, SIG_IGN);
    if (sigprocmask(SIG_BLOCK, &m, NULL))
        return -1;
    return signalfd(-1, &m, SFD_CLOEXEC | SFD_NONBLOCK);
}

int signals_read(int sfd) {
    struct signalfd_siginfo si;
    ssize_t                 r = read(sfd, &si, sizeof si);
    return r == (ssize_t)sizeof si ? (int)si.ssi_signo : 0;
}

int wl_wait(struct wl_display* d, struct pollfd* extra, int nextra, int timeout_ms) {
    struct pollfd p[16];
    if (nextra > 15)
        return -1;
    while (wl_display_prepare_read(d) != 0)
        if (wl_display_dispatch_pending(d) < 0)
            return -1;
    while (wl_display_flush(d) < 0) {
        if (errno != EAGAIN) {
            wl_display_cancel_read(d);
            return -1;
        }
        struct pollfd pf = {wl_display_get_fd(d), POLLOUT, 0};
        poll(&pf, 1, 1000);
    }
    p[0] = (struct pollfd){wl_display_get_fd(d), POLLIN, 0};
    for (int i = 0; i < nextra; i++)
        p[1 + i] = (struct pollfd){extra[i].fd, extra[i].events, 0};
    int r = poll(p, (nfds_t)(1 + nextra), timeout_ms);
    if (r < 0) {
        wl_display_cancel_read(d);
        return errno == EINTR ? 0 : -1;
    }
    if (p[0].revents & (POLLIN | POLLERR | POLLHUP)) {
        if (wl_display_read_events(d) < 0)
            return -1;
    } else {
        wl_display_cancel_read(d);
    }
    if (wl_display_dispatch_pending(d) < 0)
        return -1;
    for (int i = 0; i < nextra; i++)
        extra[i].revents = p[1 + i].revents;
    return r;
}

void log_display_error(const char* tool, struct wl_display* d) {
    int err = wl_display_get_error(d);
    if (err == EPROTO) {
        const struct wl_interface* iface = NULL;
        uint32_t                   id    = 0;
        uint32_t                   code  = wl_display_get_protocol_error(d, &iface, &id);
        logln("error", "kind=protocol interface=%s id=%u code=%u", iface ? iface->name : "?", id, code);
        fprintf(stderr, "%s: protocol error on %s@%u, code %u\n", tool, iface ? iface->name : "?", id, code);
    } else {
        logln("error", "kind=connection errno=%d", err);
        fprintf(stderr, "%s: connection to the compositor failed: %s\n", tool, strerror(err ? err : EPIPE));
    }
}
