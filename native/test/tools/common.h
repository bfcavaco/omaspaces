// Shared code of the Omaspaces native test tools (layerclient, vkbd,
// lockclient, conflog): the harness guard, timestamps, the log format,
// shared-memory buffers, simple drawing and the event loop.
//
// Every tool runs ONLY inside the nested test Hyprland of the harness
// (native/test/harness). harness_connect() refuses, before anything is sent,
// unless the environment and the compositor at the other end of the socket
// are that nested instance (see common.c).
#pragma once

#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif

#include <poll.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/types.h>
#include <wayland-client.h>

#define UNUSED(x) ((void)(x))

// ---- time ----------------------------------------------------------------
uint64_t now_ns(void);     // CLOCK_MONOTONIC, nanoseconds
uint32_t now_ms(void);     // CLOCK_MONOTONIC, milliseconds (the clock of wl input event times)

// ---- log -------------------------------------------------------------------
// One line per event: "<CLOCK_MONOTONIC ns> <event> key=value ...", the same
// shape as the plugin's debug_timing log. Line-buffered.
int  log_open(const char* path);   // NULL or "-" = stdout; returns 0 or -1
void logln(const char* event, const char* fmt, ...) __attribute__((format(printf, 2, 3)));
void logev(const char* event);     // a line with no fields
void log_close(void);

// ---- harness guard -----------------------------------------------------------
struct harness {
    char  dir[1024];  // $HARNESS_DIR
    char  sig[256];   // nested instance signature (state/sig)
    char  wl[64];     // nested socket name (state/wl_socket)
    pid_t pid;        // nested Hyprland pid (state/hypr.pid)
};

// All checks that need no connection. Returns 0 if this environment points at
// the harness's nested Hyprland, otherwise -1 with the reason in why.
int harness_check_env(struct harness* h, char* why, size_t whylen);
// harness_check_env + connect to the checked socket + SO_PEERCRED check that
// the process at the other end is the nested Hyprland. Prints the reason and
// exits with status 3 on any refusal; never returns NULL.
struct wl_display* harness_connect(const char* tool, struct harness* h);
// The peer check alone (used by harness_connect): 0 if the process at the
// other end of the connected unix socket fd is expected_pid.
int harness_check_peer(int fd, pid_t expected_pid, char* why, size_t whylen);
// Connects to one of the checked nested instance's IPC sockets, name ".socket.sock"
// (requests) or ".socket2.sock" (events), in $XDG_RUNTIME_DIR/hypr/<sig>/, and
// checks SO_PEERCRED against the nested pid. h must come from a successful
// harness_check_env/harness_connect. Returns the fd, or -1 with the reason in why.
int harness_hypr_socket(const struct harness* h, const char* name, char* why, size_t whylen);
// One Socket1 request (e.g. "j/monitors") to the checked nested instance. Returns
// a malloc'ed NUL-terminated reply (free it), or NULL with the reason in why.
char* harness_hypr_request(const struct harness* h, const char* request, char* why, size_t whylen);

// ---- colours --------------------------------------------------------------
// "RRGGBB" or "RRGGBBAA", optional leading '#'. Returns premultiplied
// ARGB8888 (the wl_shm byte order on little endian), 0 on success.
int parse_color(const char* s, uint32_t* argb);

// ---- shm buffers ------------------------------------------------------------
struct shmbuf {
    struct wl_buffer* buffer;
    uint32_t*         px;
    int               w, h, stride;  // stride in bytes
    size_t            size;
    bool              busy;          // attached and not yet released by the compositor
    uint64_t          drawn;         // tool-defined: what this buffer last showed
    bool              valid;         // tool-defined: content is complete
};
// ARGB8888 if alpha is needed, else XRGB8888. Returns 0 or -1.
int  shmbuf_create(struct wl_shm* shm, struct shmbuf* b, int w, int h, bool alpha);
void shmbuf_destroy(struct shmbuf* b);
// Picks a free buffer of size w x h from pool[n] (creating/recreating as
// needed). Returns NULL if all are busy.
struct shmbuf* shmbuf_pick(struct wl_shm* shm, struct shmbuf* pool, int n, int w, int h, bool alpha);

// ---- drawing ----------------------------------------------------------------
void fill_rect(struct shmbuf* b, int x, int y, int w, int h, uint32_t c);
// Seven-segment number with a fixed number of digits (leading zeros), so its
// box never changes size. digit_h is the height of one digit.
void number_size(int digit_h, int ndigits, int* w, int* h);
void draw_number(struct shmbuf* b, int x, int y, int digit_h, int ndigits, uint64_t value, uint32_t fg, uint32_t bg);

// ---- signals and the event loop --------------------------------------------------
// Blocks SIGINT, SIGTERM, SIGHUP, SIGUSR1, SIGUSR2 and SIGPIPE (ignored) and
// returns a signalfd for the first five; -1 on error.
int signals_fd(void);
// Reads one signal from the signalfd: its number, or 0 if none.
int signals_read(int sfd);
// One iteration of a Wayland event loop that also waits on extra fds: flushes,
// polls (timeout_ms, -1 = forever), reads and dispatches. extra[i].revents is
// filled. Returns the poll() count (0 on timeout or EINTR) or -1 when the
// connection failed.
int wl_wait(struct wl_display* d, struct pollfd* extra, int nextra, int timeout_ms);
// Logs the reason a connection failed (protocol error, EPIPE...).
void log_display_error(const char* tool, struct wl_display* d);
