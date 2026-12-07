// s2log: logs the Socket2 event stream (.socket2.sock) of the NESTED test Hyprland only,
// one line per event, with the time it arrived. For the O8 checks (openlayer>>bfcavaco-omaspaces,
// closelayer>>bfcavaco-omaspaces, omaspaces>>opened and omaspaces>>closed) and anything else
// that listens to Socket2.
//
//   s2log [--log PATH|-] [--filter PREFIX[,PREFIX...]] [--seconds S]
//
// The guard is the one of every harness tool (harness_check_env: HARNESS_DIR, the recorded
// signature is not a live one, the lock pid and its command line), and the socket's peer must
// be the nested Hyprland's pid (SO_PEERCRED). Start it with run-client.sh (or the harness's
// socket2.sh), which sets the environment.
//
// Log lines: "<CLOCK_MONOTONIC ns> <event> ...": guard, start, s2 (the raw event line,
// "name>>data"), closed (the compositor closed the socket), exit. --filter keeps only events
// whose name starts with one of the prefixes. Exits 0 on SIGINT/SIGTERM, after S seconds or
// when the socket closes; 1 on errors, 2 usage, 3 refused (not the harness).
#include "common.h"

#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static void usage(void) {
    fprintf(stderr, "usage: s2log [--log PATH|-] [--filter PREFIX[,PREFIX...]] [--seconds S]\n"
                    "  runs only inside the harness (run-client.sh)\n");
    exit(2);
}

static char  filters[16][64];
static int   nfilters;
static char* buf;
static size_t len, cap;

static bool wanted(const char* line) {
    if (!nfilters)
        return true;
    for (int i = 0; i < nfilters; i++)
        if (!strncmp(line, filters[i], strlen(filters[i])))
            return true;
    return false;
}

// Logs every complete line in buf and keeps the rest.
static void drain(void) {
    size_t start = 0;
    for (size_t i = 0; i < len; i++) {
        if (buf[i] != '\n')
            continue;
        buf[i] = 0;
        if (i > start && wanted(buf + start))
            logln("s2", "%s", buf + start);
        start = i + 1;
    }
    memmove(buf, buf + start, len - start);
    len -= start;
}

int main(int argc, char** argv) {
    const char* logpath = NULL;
    double      seconds = 0;
    for (int i = 1; i < argc; i++) {
        const char* a = argv[i];
        if (!strcmp(a, "--log") && i + 1 < argc)
            logpath = argv[++i];
        else if (!strcmp(a, "--filter") && i + 1 < argc) {
            char list[1024];
            snprintf(list, sizeof list, "%s", argv[++i]);
            for (char* tok = strtok(list, ","); tok && nfilters < 16; tok = strtok(NULL, ","))
                snprintf(filters[nfilters++], sizeof filters[0], "%s", tok);
        } else if (!strcmp(a, "--seconds") && i + 1 < argc) {
            char* end;
            seconds = strtod(argv[++i], &end);
            if (*end || seconds <= 0 || seconds > 86400)
                usage();
        } else
            usage();
    }
    int sfd = signals_fd();
    if (sfd < 0) {
        fprintf(stderr, "s2log: setup failed\n");
        return 1;
    }
    struct harness h;
    char           why[512];
    if (harness_check_env(&h, why, sizeof why)) {
        fprintf(stderr, "s2log: REFUSING: %s\n", why);
        return 3;
    }
    int fd = harness_hypr_socket(&h, ".socket2.sock", why, sizeof why);
    if (fd < 0) {
        fprintf(stderr, "s2log: REFUSING: %s\n", why);
        return 3;
    }
    log_open(logpath);
    logln("guard", "ok sig=%s pid=%d", h.sig, (int)h.pid);
    logln("start", "filters=%d", nfilters);

    cap = 1 << 16;
    buf = malloc(cap);
    if (!buf)
        return 1;
    uint64_t deadline = seconds > 0 ? now_ns() + (uint64_t)(seconds * 1e9) : 0;
    int      status   = 0;
    for (;;) {
        int timeout = -1;
        if (deadline) {
            uint64_t now = now_ns();
            if (now >= deadline)
                break;
            timeout = (int)((deadline - now) / 1000000) + 1;
        }
        struct pollfd p[2] = {{fd, POLLIN, 0}, {sfd, POLLIN, 0}};
        int           r    = poll(p, 2, timeout);
        if (r < 0) {
            if (errno == EINTR)
                continue;
            status = 1;
            break;
        }
        if (p[1].revents & POLLIN) {
            int sig = signals_read(sfd);
            if (sig) {
                logln("signal", "sig=%d", sig);
                break;
            }
        }
        if (p[0].revents & (POLLIN | POLLHUP | POLLERR)) {
            if (len + 4096 > cap) {
                if (cap >= (1u << 24)) {  // a 16 MB line: not Socket2
                    status = 1;
                    break;
                }
                char* nb = realloc(buf, cap * 2);
                if (!nb) {
                    status = 1;
                    break;
                }
                buf = nb, cap *= 2;
            }
            ssize_t n = read(fd, buf + len, cap - len - 1);
            if (n < 0 && (errno == EINTR || errno == EAGAIN))
                continue;
            if (n <= 0) {
                logev("closed");
                break;
            }
            len += (size_t)n;
            drain();
        }
    }
    close(fd);
    free(buf);
    logln("exit", "status=%d", status);
    log_close();
    return status;
}
